#!/bin/bash

set -e

FABRIC_NETWORK_PATH="../blockchain-rest-api/fabric-samples/test-network"
FABRIC_SAMPLES_PATH="../blockchain-rest-api/fabric-samples"
CRYPTO_SOURCE="$FABRIC_NETWORK_PATH/organizations"
TESTBED_PATH="$(pwd)"
CRYPTO_DEST="$TESTBED_PATH/organizations"
GRAFANA_TEMPLATE="$TESTBED_PATH/grafana-agent.yaml.template"
GRAFANA_CONFIG="$TESTBED_PATH/grafana-agent.yaml"
RESTAPI_PATH="../blockchain-rest-api/restAPI"
IMPOSTOR_PATH="../Impostor"
ARGUMENTATION_PATH="$TESTBED_PATH/argumentation-api"
BLOCKCHAIN_REST_API_PATH="../blockchain-rest-api"
EVALUATION_PATH="../among-us-evaluation"

check_grafana_config() {
  if [ ! -f "$GRAFANA_CONFIG" ]; then
    echo "❌ grafana-agent.yaml not found at $GRAFANA_CONFIG"
    echo "   You must run './setup-testbed.sh init' first to generate it."
    exit 1
  fi

  if grep -q 'username: <userid>' "$GRAFANA_CONFIG" || \
     grep -q 'password: <insert password>' "$GRAFANA_CONFIG" || \
     grep -q 'url: <remote_write_url>' "$GRAFANA_CONFIG"; then
    echo "❌ grafana-agent.yaml is not configured. Please set your Grafana Cloud USERNAME, API KEY, and remote_write URL."
    echo "   Edit the file and replace:"
    echo "     - 'username: <userid>'"
    echo "     - 'password: <insert password>'"
    echo "     - 'url: <remote_write_url>'"
    echo "   with your actual credentials and endpoint."
    exit 1
  fi
}

monitor_containers() {
  local test_id="$1"
  local annotation_time="$2"
  mkdir -p sessions/performance
  local logfile="sessions/performance/test_info_testid${test_id}_annotationtime${annotation_time}.csv"

  # Intestazione CSV (senza le ultime due colonne)
  echo "sample_id,timestamp,container_name,container_id,mem_used_mb,mem_limit_mb,cpu_percent,net_rx_kb,net_tx_kb" > "$logfile"

  local sample_id=1

  while true; do
    local status
    status=$(docker inspect -f '{{.State.Status}}' impostor-serverreplay 2>/dev/null || echo "not found")

    if [ "$status" == "exited" ]; then
      echo "🛑 impostor-serverreplay exited. Final metrics will be saved."
      break
    elif [ "$status" != "running" ]; then
      echo "❌ impostor-serverreplay not running. Stopping monitoring."
      break
    fi

    local timestamp
    timestamp=$(date -Iseconds)

    docker stats --no-stream --format "{{.Name}},{{.ID}},{{.MemUsage}},{{.CPUPerc}},{{.NetIO}}" | while IFS= read -r line; do
      container_name=$(echo "$line" | cut -d',' -f1)
      container_id=$(echo "$line" | cut -d',' -f2)
      mem_usage=$(echo "$line" | cut -d',' -f3)
      cpu_perc=$(echo "$line" | cut -d',' -f4 | tr -d '%')
      net_io=$(echo "$line" | cut -d',' -f5)

      # Memoria
      mem_used=$(echo "$mem_usage" | cut -d'/' -f1 | xargs)
      mem_limit=$(echo "$mem_usage" | cut -d'/' -f2 | xargs)

      convert_to_mb() {
        val=$(echo "$1" | grep -oE '[0-9.]+')
        unit=$(echo "$1" | grep -oE '[A-Za-z]+$')
        case "$unit" in
          kB|KiB) awk "BEGIN {printf \"%.2f\", $val / 1024}" ;;
          MB|MiB) awk "BEGIN {printf \"%.2f\", $val}" ;;
          GB|GiB) awk "BEGIN {printf \"%.2f\", $val * 1024}" ;;
          *) echo "0.00" ;;
        esac
      }

      mem_used_mb=$(convert_to_mb "$mem_used")
      mem_limit_mb=$(convert_to_mb "$mem_limit")

      # Rete
      net_rx=$(echo "$net_io" | cut -d'/' -f1 | xargs)
      net_tx=$(echo "$net_io" | cut -d'/' -f2 | xargs)

      convert_to_kb() {
        val=$(echo "$1" | grep -oE '[0-9.]+')
        unit=$(echo "$1" | grep -oE '[A-Za-z]+$')
        case "$unit" in
          kB|KiB) awk "BEGIN {printf \"%.0f\", $val}" ;;
          MB|MiB) awk "BEGIN {printf \"%.0f\", $val * 1024}" ;;
          GB|GiB) awk "BEGIN {printf \"%.0f\", $val * 1024 * 1024}" ;;
          *) echo "0" ;;
        esac
      }

      net_rx_kb=$(convert_to_kb "$net_rx")
      net_tx_kb=$(convert_to_kb "$net_tx")

      # Filtra solo container in impostor-net o fabric_test
      if docker inspect "$container_name" --format '{{json .NetworkSettings.Networks}}' 2>/dev/null | grep -q 'fabric_test\|impostor-net'; then
        echo "$sample_id,$timestamp,$container_name,$container_id,$mem_used_mb,$mem_limit_mb,$cpu_perc,$net_rx_kb,$net_tx_kb" >> "$logfile"
      fi
    done

    sample_id=$((sample_id + 1))
    sleep 3
  done
}




update_grafana_target() {
  local target="$1"
  echo "🔧 Updating grafana-agent.yaml with target: $target"
  sed -i "s|- targets: \[.*\]|- targets: ['$target']|" "$GRAFANA_CONFIG"
}

reset_with_retry() {
  echo "🛑 Forcing containers to not restart..."
  docker update --restart=no peer0org1_basic_ccaas peer0org2_basic_ccaas 2>/dev/null || true

  echo "🗑️ Removing all containers using basic_ccaas_image:latest..."
  docker ps -a --filter ancestor=basic_ccaas_image:latest --format "{{.ID}}" | xargs -r docker rm -f

  echo "🧹 Resetting testbed state..."

  echo "🛑 Stopping docker-compose services..."
  docker compose down

  cd "$FABRIC_NETWORK_PATH"
  ./network.sh down

  attempt=1
  max_attempts=3
  while docker network ls --filter name=fabric_test --format '{{.Name}}' | grep -q '^fabric_test$'; do
    if [ "$attempt" -ge "$max_attempts" ]; then
      echo "❌ Network 'fabric_test' still exists after $attempt attempts. Remove it manually: docker network rm fabric_test"
      exit 1
    fi
    echo "⚠️ Network 'fabric_test' still in use. Retrying reset in 5 seconds (attempt $attempt)..."
    sleep 5
    ./network.sh down
    attempt=$((attempt+1))
  done

  cd "$TESTBED_PATH"
  rm -rf "$CRYPTO_DEST"

  echo "✅ All services stopped, chaincode containers removed, and crypto material cleaned."
}

status_test_replay() {
  echo "🔍 Checking testbed with internal Impostor Replay..."
  local status=$(docker inspect -f '{{.State.Status}}' impostor-serverreplay 2>/dev/null || echo "not found")
  if [ "$status" == "running" ]; then
    echo "✅ impostor-serverreplay is running. Test in progress."
  elif [ "$status" == "exited" ]; then
    echo "🟡 impostor-serverreplay is stopped. Test may have finished."
  else
    echo "❌ impostor-serverreplay container not found."
  fi
}

status_test_infrastructure() {
  echo "🔍 Checking containers on networks fabric_test and impostor-net..."
  docker ps -a --format "{{.Names}} {{.State}}" | while read name state; do
    if docker inspect "$name" --format '{{json .NetworkSettings.Networks}}' | grep -q 'fabric_test\|impostor-net'; then
      if [ "$state" == "running" ]; then
        echo "✅ $name: on"
      else
        echo "🔴 $name: off"
      fi
    fi
  done
}

update_impostor_config() {
  local test_id="$1"
  local annotation_time="${2:-1000}"  # default = 1000
  local config_file="$TESTBED_PATH/appsettings.json"

  if [ ! -f "$config_file" ]; then
    echo "❌ Configuration file appsettings.json not found at $config_file"
    exit 1
  fi

  if [[ ! "$test_id" =~ ^[0-9]+$ ]]; then
    echo "❌ Invalid test ID: '$test_id'. Must be a numeric value."
    exit 1
  fi

  if [[ ! "$annotation_time" =~ ^[0-9]+$ ]]; then
    echo "❌ Invalid annotation interval: '$annotation_time'. Must be a numeric value."
    exit 1
  fi

  echo "🛠️ Updating appsettings.json:"
  echo "    - \"TestId\" to $test_id"
  echo "    - \"AnnotationIntervalMs\" to $annotation_time"

  sed -i -E 's/("TestId": )[0-9]+/\1'"$test_id"'/' "$config_file"
  sed -i -E 's/("AnnotationIntervalMs": )[0-9]+/\1'"$annotation_time"'/' "$config_file"
}

wait_for_replay_to_exit() {
  local test_id="$1"
  local annotation_time="$2"
  echo "⏳ Waiting for replay container to complete... (this may take a few minutes)"
  while true; do
    status=$(docker inspect -f '{{.State.Status}}' impostor-serverreplay 2>/dev/null || echo "not found")
    if [ "$status" == "exited" ]; then
      echo "🟡 Replay container exited for testid=$test_id, annotationtime=$annotation_time."
      break
    elif [ "$status" == "running" ]; then
      sleep 5
    else
      echo "❌ Container impostor-serverreplay not found."
      break
    fi
  done
}

case "$1" in

  clone-projects)
    echo "🔄 Cloning required repositories..."

    if [ -d "$IMPOSTOR_PATH" ]; then
      echo "⚠️ Impostor folder already exists, skipping clone."
    else
      git clone --branch integration_online http://swotsisinflab.northeurope.cloudapp.azure.com/gitlab/research-projects/upside/Impostor.git "$IMPOSTOR_PATH"
      echo "✅ Cloned Impostor (integration_online branch)."
    fi

    if [ -d "$EVALUATION_PATH" ]; then
      echo "⚠️ among-us-evaluation folder already exists, skipping clone."
    else
      git clone http://swotsisinflab.northeurope.cloudapp.azure.com/gitlab/research-projects/upside/among-us-evaluation.git "$EVALUATION_PATH"
      echo "✅ Cloned among-us-evaluation."
    fi

    if [ -d "$BLOCKCHAIN_REST_API_PATH" ]; then
      echo "⚠️ blockchain-rest-api folder already exists, skipping clone."
    else
      git clone --recursive http://swotsisinflab.northeurope.cloudapp.azure.com/gitlab/research-projects/upside/blockchain-rest-api.git "$BLOCKCHAIN_REST_API_PATH"
      echo "✅ Cloned blockchain-rest-api with submodules."
    fi
    echo "⚙️ Marking configtx.yaml as unchanged (local override)..."
    cd "$FABRIC_SAMPLES_PATH"
    git update-index --assume-unchanged test-network/configtx/configtx.yaml
    cd "$TESTBED_PATH"
    ;;

  update-projects)
    echo "🔁 Updating required repositories..."

    if [ -d "$IMPOSTOR_PATH" ]; then
      echo "🔄 Updating Impostor..."
      cd "$IMPOSTOR_PATH"
      git pull origin integration
      cd "$TESTBED_PATH"
    else
      echo "❌ Impostor folder not found. Run './setup-testbed.sh clone-projects' first."
    fi

    if [ -d "$EVALUATION_PATH" ]; then
      echo "🔄 Updating among-us-evaluation..."
      cd "$EVALUATION_PATH"
      git pull
      cd "$TESTBED_PATH"
    else
      echo "❌ among-us-evaluation folder not found. Run './setup-testbed.sh clone-projects' first."
    fi

    if [ -d "$BLOCKCHAIN_REST_API_PATH" ]; then
      echo "🔄 Updating blockchain-rest-api and submodules..."
      cd "$BLOCKCHAIN_REST_API_PATH"
      git pull
      git submodule update --init --recursive
      cd "$TESTBED_PATH"
    else
      echo "❌ blockchain-rest-api folder not found. Run './setup-testbed.sh clone-projects' first."
    fi
    ;;

  build-testbed-images)
    echo "🔧 Step 1 – Building Impostor with Semantic Annotator (Replay)..."
    cd "$IMPOSTOR_PATH"
    docker buildx build \
      --platform linux/amd64 \
      --build-arg TARGETARCH=amd64 \
      --build-arg VERSIONSUFFIX=docker \
      -f Dockerfile-semantic \
      -t impostor-serverreplay:latest \
      .

    echo "🔧 Step 2 – Building Impostor Parametric Server..."
    docker buildx build \
      --platform linux/amd64 \
      --build-arg TARGETARCH=amd64 \
      --build-arg VERSIONSUFFIX=docker \
      -t impostor-server:latest \
      -f Dockerfile-parametric \
      .
    
    echo "🔧 Step 3 – Building Strategic Web API..."
    docker build -t strategic-webapi -f src/Strategic.WebApi/Dockerfile .

    echo "🔧 Step 4 – Building Evaluation React App..."
    cd "$EVALUATION_PATH"
    docker build -t evaluation-app .

    echo "🔧 Step 5 – Building Blockchain ReST API..."
    cd "$RESTAPI_PATH"
    docker build -t impostor-blockchain-api .

    echo "🔧 Step 6 – Building Argumentation API..."
    cd "$ARGUMENTATION_PATH"
    docker build -t argumentation-app .

    cd "$TESTBED_PATH"
    echo "✅ All images built."
    ;;
	
  build-fabric-images)
    echo "🔧 Building prerequisites for Hyperledger Fabric..."
    cd "$FABRIC_NETWORK_PATH"
    ./network.sh prereq -i 2.5.9 -cai 1.5.12
    cd "$TESTBED_PATH"
    echo "✅ Fabric prerequisites built."
    ;;
	
  build-all-images)
    echo "🔨 Building all Docker images and Fabric prerequisites..."
    ./setup-testbed.sh build-testbed-images
    ./setup-testbed.sh build-fabric-images
    echo "✅ All Docker images and Fabric prerequisites built successfully."
    ;;
	
  init)
    echo "📥 Copying updated ontology file..."
    cp ./argumentation-api/ontologies/among_us_v1_2.owl ../blockchain-rest-api/chaincode/ont_revAmongUs_1.owl

    echo "⚙️ Marking configtx.yaml as unchanged (local override)..."
    cd "$FABRIC_SAMPLES_PATH"
    git update-index --assume-unchanged test-network/configtx/configtx.yaml

    cd "$TESTBED_PATH"
    echo "⚙️ Overwriting configtx.yaml for Fabric network..."
    cp ./configtx.yaml ../blockchain-rest-api/fabric-samples/test-network/configtx/configtx.yaml

    echo "🔄 Initializing Fabric network..."
    cd "$FABRIC_NETWORK_PATH"
    ./network.sh up createChannel
    ./network.sh deployCCAAS -ccn basic -ccp ../../chaincode/ -ccl java
    cd "$TESTBED_PATH"

    echo "📁 Copying crypto material to testbed folder..."
    rm -rf "$CRYPTO_DEST"
    cp -r "$CRYPTO_SOURCE" "$CRYPTO_DEST"

    echo "📝 Creating grafana-agent.yaml if not present..."
    if [ ! -f "$GRAFANA_CONFIG" ]; then
      cp "$GRAFANA_TEMPLATE" "$GRAFANA_CONFIG"
      echo "⚠️  Reminder: edit grafana-agent.yaml and set your USERNAME and PASSWORD"
    else
      echo "✔️  grafana-agent.yaml already exists."
    fi

    echo "✅ Initialization complete. You can now run: ./setup-testbed.sh start-testbed-with-replay"
    ;;

  reset)
    reset_with_retry
    ;;

  reset-init)
    ./setup-testbed.sh reset
    ./setup-testbed.sh init
    ;;

  reset-build-init)
    ./setup-testbed.sh reset
    ./setup-testbed.sh build-images
    ./setup-testbed.sh init
    ;;

  start-testbed-with-replay)
    test_id=1
    annotation_time=1000
	monitor=true  # default value


    for arg in "$@"; do
      case $arg in
        --testid=*)
          test_id="${arg#*=}"
          ;;
        --annotationtime=*)
          annotation_time="${arg#*=}"
          ;;
		--monitor=*)
		  monitor="${arg#*=}"
          ;;
      esac
    done
	
	if [[ -n "$monitor" && "$monitor" != "true" && "$monitor" != "false" ]]; then
      echo "❌ Invalid --monitor value: '$monitor'. Must be either 'true' or 'false'."
      exit 1
    fi
	
	if [[ ! "$test_id" =~ ^[1-9]$ ]]; then
      echo "❌ Invalid --testid value: '$test_id'. Must be an integer between 1 and 9."
      exit 1
    fi
	
	if [[ ! "$annotation_time" =~ ^[0-9]+$ ]] || (( annotation_time < 100 || annotation_time > 30000 )); then
      echo "❌ Invalid --annotationtime value: '$annotation_time'. Must be an integer between 100 and 30000 ms."
      exit 1
    fi

    update_impostor_config "$test_id" "$annotation_time"
    check_grafana_config
    update_grafana_target "impostor-serverreplay:5000"
    echo "🚀 Starting full testbed (including Impostor Replay container)..."
    docker compose up -d
	
	if [ "$monitor" == "true" ]; then
		echo "📊 Starting live container monitoring..."
		monitor_containers "$test_id" "$annotation_time"
	fi
	
    echo "✅ Full testbed with replay container is now ready. All services should be up and running."
    ;;


  start-testbed-with-external-replay)
    check_grafana_config
    update_grafana_target "host.docker.internal:5000"
    echo "📡 Starting external replay server (docker-compose-replay-hosted.yml)..."
    docker compose -f docker-compose-replay-hosted.yml up -d
	
	echo "⏳ Waiting 10 seconds for the Blockchain ReST API and other services to initialize..."
    sleep 10

    echo "✅ External replay testbed is now ready. All services should be up and running."
    ;;

  status-test-replay)
    status_test_replay
    ;;
	
  status-test-infrastructure)
    status_test_infrastructure
    ;;

  run-multiple-tests)
    iterations=""
    annotationtimes=""
	monitor="true"
    for arg in "$@"; do
      case $arg in
        --iterations=*) iterations="${arg#*=}" ;;
        --annotationtimes=*) annotationtimes="${arg#*=}" ;;
		--monitor=*) monitor="${arg#*=}" ;;
        *) ;;
      esac
    done

	if [[ -n "$monitor" && "$monitor" != "true" && "$monitor" != "false" ]]; then
      echo "❌ Invalid --monitor value: '$monitor'. Must be either 'true' or 'false'."
      exit 1
    fi
	
    if [[ ! "$iterations" =~ ^[0-9]+$ ]]; then
      echo "❌ Invalid --iterations. Must be a number."
      exit 1
    fi

    IFS=',' read -ra annotation_list <<< "$annotationtimes"
    for annotation_time in "${annotation_list[@]}"; do
      if [[ ! "$annotation_time" =~ ^[0-9]+$ ]]; then
        echo "❌ Invalid annotation time: $annotation_time"
        exit 1
      fi
    done

    check_grafana_config

    for annotation_time in "${annotation_list[@]}"; do
      echo "🔁 Running $iterations iterations for annotation time: $annotation_time"
      for (( i=1; i<=iterations; i++ )); do
        echo "🧪 Iteration $i / $iterations (annotationtime=$annotation_time)"

        ./setup-testbed.sh reset-init
        ./setup-testbed.sh start-testbed-with-replay --testid="$i" --annotationtime="$annotation_time" --monitor="$monitor"
        wait_for_replay_to_exit "$i" "$annotation_time"

        echo "⏳ Waiting 60 seconds before next iteration..."
        sleep 60
      done
    done
	
	echo "🧹 Final cleanup: stopping all containers..."
    ./setup-testbed.sh reset

    echo "✅ All iterations completed."
    ;;

    *)
    echo "Usage:"
    echo "  ./setup-testbed.sh <command>"
    echo ""
    echo "Available commands:"
    echo "  clone-projects                     Clone Impostor and blockchain-rest-api repositories."
    echo "  update-projects                    Pull updates and refresh submodules."
    echo "  build-testbed-images              Build Docker images for Impostor, Blockchain REST API, and Argumentation."
    echo "  build-fabric-images               Build prerequisites and images required by Hyperledger Fabric network."
    echo "  build-all-images                  Build all images, including testbed and Fabric prerequisites."
	echo "  init                               Initialize Fabric network, install chaincode, copy configs."
    echo "  reset                              Stop services and clean up Fabric and crypto artifacts."
    echo "  reset-init                         Reset and initialize environment (without rebuilding images)."
    echo "  reset-build-init                   Reset, rebuild Docker images, and initialize everything."
    echo "  start-testbed-with-replay         Start full testbed with internal Impostor replay."
    echo "                                      Optional flags:"
    echo "                                        --testid=<value> (default: 1)"
    echo "                                        --annotationtime=<ms> (default: 1000)"
    echo "                                        --monitor=true (optional: enables CSV monitoring of containers)"
    echo "  start-testbed-with-external-replay Start services expecting external Impostor replay on host."
    echo "  status-test-replay                Show status of Impostor Replay container."
    echo "  status-test-infrastructure        List containers on fabric_test and impostor-net networks."
    echo "  run-multiple-tests                Run batch test cycles using:"
    echo "                                      --iterations=<n> (per annotation time)"
    echo "                                      --annotationtimes=<list> (comma-separated)"
    echo "                                      --monitor=true (optional: enables monitoring during each test)"
    echo ""
    echo "Examples:"
    echo "  ./setup-testbed.sh clone-projects"
    echo "  ./setup-testbed.sh build-images"
    echo "  ./setup-testbed.sh reset-build-init"
    echo "  ./setup-testbed.sh start-testbed-with-replay --testid=2 --annotationtime=500 --monitor=true"
    echo "  ./setup-testbed.sh run-multiple-tests --iterations=3 --annotationtimes=1000,2000 --monitor=true"
    echo ""
    exit 1
	;;
esac
