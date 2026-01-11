# 🧐 AmongUs Testbed with Semantic Annotator and Hyperledger Fabric

This testbed provides a full experimental environment for validating the Semantic Annotator plugin integrated into the [Impostor](http://swotsisinflab.northeurope.cloudapp.azure.com/gitlab/research-projects/upside/Impostor.git) game architecture, combined with a Hyperledger Fabric backend, a Blockchain ReST API, and an argumentation engine. Monitoring is supported via Grafana Agent.

---

## ⚙️ Prerequisites

This testbed depends on three main repositories:
- `amongus-testbed` (this project)
- `blockchain-rest-api` (includes Fabric network, chaincode, and ReST API)
- `Impostor` (branch: `integration`, includes the Semantic Annotator plugin)

If you are using the **quick setup script**, these will be automatically cloned in the correct structure using:

```bash
./setup-testbed.sh clone-projects
```

> ℹ️ You don't need to manually clone the repositories if you're using the script.
> It ensures the correct folder structure and branches/submodules are set up automatically.

If you prefer manual cloning, the expected folder structure is:

```
/your-workspace/
├── amongus-testbed/          ← this project
│   ├── docker-compose.yml
│   ├── grafana-agent.yaml.template
│   ├── argumentation-api/
│   └── README.md
├── blockchain-rest-api/
│   ├── fabric-samples/
│   ├── restAPI/
│   └── chaincode/
└── Impostor/ (branch: integration)
    ├── Dockerfile-semantic
    └── plugins/SemanticAnnotator/
```

---

## 🔧 Quick Setup with Script

The testbed includes a helper script `setup-testbed.sh` that automates cloning, building, initialization, monitoring, and cleanup steps.

### 🛠️ Available Commands

| Command                              | Description                                                                 |
|--------------------------------------|-----------------------------------------------------------------------------|
| `clone-projects`                     | Clones required repositories into the correct folder structure.             |
| `update-projects`                    | Pulls latest updates for both projects and submodules.                      |
| `build-testbed-images`               | Builds Docker images for Impostor, Blockchain REST API, and Argumentation.  |
| `build-fabric-images`                | Builds prerequisites and images required by Hyperledger Fabric network.     |
| `build-all-images`                   | Builds all testbed and Fabric Docker images.                                |
| `init`                               | Initializes the Fabric network, installs chaincode, copies crypto/configs.  |
| `reset`                              | Stops all containers, removes Fabric network and crypto material.           |
| `reset-init`                         | Resets and re-initializes the environment without rebuilding images.        |
| `reset-build-init`                   | Resets, rebuilds all containers, and re-initializes the environment.        |
| `start-testbed-with-replay`          | Starts full testbed including internal Impostor replay container.           |
| `start-testbed-with-external-replay` | Starts testbed services expecting external Impostor replay on host.         |
| `status-test-replay`                 | Shows status of the `impostor-serverreplay` container.                      |
| `status-test-infrastructure`         | Lists containers on `fabric_test` and `impostor-net`, with `on`/`off` state.|
| `run-multiple-tests`                | Executes N test iterations per annotation time (comma-separated list).      |


### ✅ Typical Workflow

```bash
./setup-testbed.sh clone-projects  
./setup-testbed.sh update-projects  
./setup-testbed.sh build-all-images  
./setup-testbed.sh init  
./setup-testbed.sh start-testbed-with-replay --testid=1 --annotationtime=1000 --monitor=true
```

To reset everything and restart:

```bash
./setup-testbed.sh reset-build-init
```

> ⚠️ During `init`, the file `chaincode/ont_revAmongUs_1.owl` is automatically overwritten with the latest `among_us_v1_2.owl` from the `argumentation-api` folder.

> ⚠️ You must **edit `grafana-agent.yaml`** and set your **Grafana Cloud username and API key** before starting the services.

---

## 🔧 Build Images

The script supports separate and full builds of all required Docker images.

### 🔨 Build Testbed Images (Impostor, Blockchain API, Argumentation)

Run the following command:

./setup-testbed.sh build-testbed-images

This builds:

- impostor-serverreplay:latest (Impostor with Semantic Annotator)
- impostor-blockchain-api (Blockchain ReST API)
- argumentation-app (Argumentation Engine)

### 🧱 Build Fabric Prerequisites

Run:

./setup-testbed.sh build-fabric-images

This runs Fabric prerequisite setup using:

./network.sh prereq -i 2.5.9 -cai 1.5.12

### 🧰 Build All Images (Recommended)

Run:

./setup-testbed.sh build-all-images

Equivalent to running both `build-testbed-images` and `build-fabric-images`.  
Use this for a complete setup from scratch.

---

## ▶️ Start the Testbed (with Replay Container)

./setup-testbed.sh start-testbed-with-replay --testid=2 --annotationtime=500 --monitor=true

This will:

- Set `"TestId": 42` and `"AnnotationIntervalMs": 500` in `appsettings.json`
- If not specified, `--testid` defaults to `1`, `--annotationtime` to `1000`, and `--monitor` to `true`
- Update the target in `grafana-agent.yaml` to `impostor-serverreplay:5000`
- Start all services using `docker compose up -d`
- If `--monitor=true`, collect runtime metrics of all containers in `sessions/performance/`

> ⚠️ If `grafana-agent.yaml` still contains placeholders like `<userid>`, `<insert password>`, or `<remote_write_url>`,  
> the testbed will **not** be started.  
> You must edit the file and replace:
>
> - `username: <userid>`
> - `password: <insert password>`
> - `url: <remote_write_url>`
>
> with your actual **Grafana Cloud credentials** and **remote write endpoint**.


---

## 🔁 Batch Testing with `run-multiple-tests`

To automate multiple testbed executions with different `TestId` and `AnnotationIntervalMs` values, you can use:

    ./setup-testbed.sh run-multiple-tests --iterations=<number> --annotationtimes=<comma_list> [--monitor=true|false]

### 📌 Parameters

- `--iterations`: number of test repetitions for each annotation time.
- `--annotationtimes`: list of annotation times (in milliseconds), separated by commas (e.g., `1000,2000,3000`).
- `--monitor`: *(optional)* enable (`true`, default) or disable (`false`) resource monitoring for each test.

### 🧪 What It Does

For each annotation time, the script will:

1. Reset and initialize the environment (`reset-init`)
2. Start the testbed using the replay container with the specified `--testid` and `--annotationtime`
3. Optionally monitor container metrics (if `--monitor=true`)
4. Wait for `impostor-serverreplay` container to exit
5. Wait 60 seconds before the next test to ensure cleanup
6. Proceed to the next iteration or annotation time
7. At the end of all tests, stop the environment (`reset`)


### ✅ Example

./setup-testbed.sh run-multiple-tests --iterations=3 --annotationtimes=1000,2000 --monitor=true

This will execute:

- 3 tests with annotation time `1000`
- 3 tests with annotation time `2000`

for a total of 6 test executions, each with performance logging enabled (CSV files in `sessions/performance/`).

> ℹ️ This command is useful for benchmarking or evaluating annotation strategies over multiple runs and configurations.


## 🌐 Start the Testbed (with External Replay)

```bash
./setup-testbed.sh start-testbed-with-external-replay
```

> ⚠️ If `grafana-agent.yaml` still contains `<YOUR_USERNAME>` or `<YOUR_API_KEY>`, execution will pause and remind you to complete the configuration.
> You must set your **Grafana Cloud credentials** before services can be started.

---

## 🚫 Cleanup

```bash
./setup-testbed.sh reset
```

---

## 📦 Check Running Containers

Check current status of the testbed containers:

```bash
./setup-testbed.sh status-test-replay
```

Shows whether the internal impostor-serverreplay container is running or has stopped.

```bash
./setup-testbed.sh status-test-infrastructure
```

Lists all containers attached to the fabric_test or impostor-net Docker networks,
showing each container as on (running) or off (stopped).

---

## 📊 Grafana Agent Configuration

The `grafana-agent.yaml` file is used to push metrics to your Grafana Cloud account.  
A template is provided as `grafana-agent.yaml.template`.

When running the setup script, the correct target for metrics is automatically configured based on the type of start:

- If you run `start-testbed-with-replay`, the agent target will be set to:

  - targets: ['impostor-serverreplay:5000']

- If you run `start-testbed-with-external-replay`, the agent target will be set to:

  - targets: ['host.docker.internal:5000']

This automatic update is performed by the script before the services are started.

> ⚠️ However, you must manually edit `grafana-agent.yaml` and replace:
>
> - `username: <userid>`
> - `password: <insert password>`
> - `url: <remote_write_url>`
>
> with your actual Grafana Cloud credentials and **remote write endpoint**.
>
> The testbed will not start unless all three fields are correctly set.

> ℹ️ Example URL format:  
> `https://prometheus-prod-24-prod-eu-west-2.grafana.net/api/prom/push`

---

## 📊 Monitoring and Metrics Collection

If `--monitor=true`, for every test session a CSV file is saved to:

`sessions/performance/test_info_testid<id>_annotationtime<value>.csv`

This file includes sampled runtime metrics for each container in the Docker networks `impostor-net` and `fabric_test`.

### 📄 CSV Fields

| Field          | Description                                                  |
|----------------|--------------------------------------------------------------|
| `sample_id`    | Progressive sample index (incremental at each loop)          |
| `timestamp`    | ISO-formatted timestamp of sampling                          |
| `container_name` | Name of the container                                      |
| `container_id` | Docker container ID                                          |
| `mem_used_mb`  | Memory used by the container in megabytes (MB)               |
| `mem_limit_mb` | Memory limit allocated to the container in MB                |
| `cpu_percent`  | CPU usage in percent                                         |
| `net_rx_kb`    | Network received traffic (RX) in kilobytes (KB)              |
| `net_tx_kb`    | Network transmitted traffic (TX) in kilobytes (KB)           |

_Last updated: 2025-06-27_
