# Network Security — End-to-End MLOps Phishing Detector

[![CI / CD](https://github.com/sudeepkumarshahi/phishing-url-detector-mlops/actions/workflows/main.yml/badge.svg)](https://github.com/sudeepkumarshahi/phishing-url-detector-mlops/actions/workflows/main.yml)
[![Python 3.12](https://img.shields.io/badge/Python-3.12-3776AB.svg?logo=python&logoColor=white)](requirements.txt)
[![FastAPI](https://img.shields.io/badge/FastAPI-0.168.3-009688.svg?logo=fastapi&logoColor=white)](app.py)
[![MLflow](https://img.shields.io/badge/MLflow-3.18.2-0194E2.svg?logo=mlflow&logoColor=white)](networksecurity/components/model_trainer.py)
[![Docker](https://img.shields.io/badge/Docker-Containerized-2496ED.svg?logo=docker&logoColor=white)](Dockerfile)

An end-to-end MLOps project that classifies websites as **phishing (`0`)** or **legitimate (`1`)** from 30 numeric features. It covers the complete lifecycle: MongoDB data ingestion, schema and drift validation, imputation-based transformation, multi-model training with MLflow experiment tracking, a FastAPI inference service, and containerized deployment to AWS EC2 through GitHub Actions and ECR.

> Based on the Udemy *Complete Machine Learning & Data Science Program* MLOps section, adapted to use **local MLflow** (no DagsHub account required) and **AWS S3/ECR/EC2** for deployment.

## Contents

- [Key Features](#key-features)
- [Architecture](#architecture)
- [Pipeline Diagrams](#pipeline-diagrams)
- [Tech Stack](#tech-stack)
- [Dataset & Labels](#dataset--labels)
- [Results](#results)
- [Local Setup](#local-setup)
- [API Reference](#api-reference)
- [Configuration & Secrets](#configuration--secrets)
- [CI/CD & AWS Deployment](#cicd--aws-deployment)
- [Project Structure](#project-structure)
- [Known Limitations](#known-limitations)
- [Troubleshooting](#troubleshooting)
- [Further Reading](#further-reading)

## Key Features

- **Modular four-stage pipeline** — ingestion → validation → transformation → model trainer, each producing a typed artifact under `Artifacts/<timestamp>/`.
- **MongoDB as the data source of truth** — raw CSV loaded once into MongoDB; every training run reads from the collection and freezes a feature-store snapshot.
- **Data validation** — schema-file check against `data_schema/schema.yaml` plus a per-column Kolmogorov–Smirnov drift report (`report.yaml`, threshold `0.05`).
- **Leakage-safe preprocessing** — `KNNImputer(n_neighbors=3)` fitted on the training split only and serialized to `final_model/preprocessor.pkl`.
- **Automated model selection** — `GridSearchCV(cv=3)` over five scikit-learn classifiers; best model exported to `final_model/model.pkl`.
- **Experiment tracking** — train/test F1, precision, and recall logged to a local MLflow run (`mlflow.db` + `mlruns/`).
- **FastAPI serving** — interactive Swagger UI with a working file-upload picker, HTML results table, and CSV prediction output.
- **Cloud delivery** — GitHub Actions CI/CD builds a Docker image, publishes to Amazon ECR, and deploys to a self-hosted EC2 runner; run artifacts and models are synced to Amazon S3.

## Architecture

```mermaid
flowchart LR
    CSV["Network_Data/phisingData.csv"] -->|"push_data.py (once)"| MONGO[("MongoDB<br/>sushantbabu100_db.NetworkData")]
    MONGO --> ING["1. Data Ingestion<br/>feature store + 80/20 split"]
    ING --> VAL["2. Data Validation<br/>schema + KS drift report"]
    VAL --> TRANS["3. Data Transformation<br/>label remap + KNNImputer"]
    TRANS --> TRN["4. Model Trainer<br/>GridSearchCV + metrics"]
    TRN --> MLFLOW[("MLflow<br/>mlflow.db / mlruns")]
    TRN --> MODEL["final_model/<br/>model.pkl + preprocessor.pkl"]
    MODEL --> API["FastAPI :8000<br/>POST /predict"]
    API --> OUT["prediction_output/output.csv<br/>+ HTML table"]
    TRN -->|"GET /train"| S3[("Amazon S3<br/>network1security45")]
    CI["GitHub Actions<br/>CI → ECR → EC2 runner"] -.-> API
```

The Docker container serves on port `8000` and is published on the EC2 host as `8080:8000`.

## Pipeline Diagrams

Stage-by-stage diagrams from the project walkthrough:

### 1. Project Structure

![Project Structure](images/1_project_structure.png)

### 2. Data Ingestion

![Data Ingestion](images/2_data_ingestion.png)

### 3. Data Validation

![Data Validation](images/3_data_validation.png)

### 4. Data Transformation

![Data Transformation](images/4_data_transformation.png)

### 5. Model Trainer

![Model Trainer](images/6_model_trainer_detail.png)

## Tech Stack

| Layer | Tools |
| --- | --- |
| Language & packaging | Python 3.12+, `setup.py`, `requirements.txt` |
| Data source | MongoDB (`pymongo`) |
| Data processing | `pandas`, `numpy`, `scikit-learn` (KNNImputer, GridSearchCV) |
| Validation | `scipy.stats.ks_2samp`, `PyYAML` |
| Experiment tracking | MLflow 3 (local SQLite backend + file store) |
| Serving | FastAPI, Uvicorn, Jinja2, `python-multipart` |
| Containerization | Docker (`python:3.12-slim-bookworm`, `awscli`) |
| CI/CD | GitHub Actions, Amazon ECR, self-hosted EC2 runner |
| Artifact storage | Amazon S3 (`network1security45`) |

## Dataset & Labels

`Network_Data/phisingData.csv` contains **11,055 rows × 31 integer columns**: 30 numeric features plus the `Result` target (`1` = 6,157 rows / 55.7%, `-1` = 4,898 rows / 44.3%). Features are ordinal/categorical integers, not raw URLs.

| Stage | Phishing | Legitimate | Where |
| --- | --- | --- | --- |
| Raw CSV / MongoDB (`Result`) | `-1` | `1` | `Network_Data/phisingData.csv` |
| Training arrays (`train.npy`, `test.npy`) | `0` | `1` | `data_transformation.py` → `.replace(-1, 0)` |
| API output (`predicted_column`) | `0.0` | `1.0` | `prediction_output/output.csv` |

**Split:** 80/20 train/test (`DATA_TRANSFORMATION` reads the split written by ingestion: 8,844 train rows, 2,211 test rows). Missing values (`"na"` → `NaN`) are imputed with `KNNImputer(n_neighbors=3, weights="uniform")` fitted on the training data only. `valid_data/test.csv` is a small 12-row sample for testing `/predict`; it is not the pipeline's test split.

## Results

Metrics from the most recent completed local MLflow run (`Default` experiment, SQLite backend):

| Split | F1 | Precision | Recall |
| --- | ---: | ---: | ---: |
| Train | 0.9917 | 0.9909 | 0.9925 |
| Test | 0.9743 | 0.9668 | 0.9819 |
| 12-row `/predict` smoke test | 12 / 12 correct | — | — |

Results vary per run because `GridSearchCV` selects among five classifiers:

- `RandomForestClassifier` (`n_estimators`: 8, 16, 32, 128, 256)
- `DecisionTreeClassifier`
- `GradientBoostingClassifier`
- `LogisticRegression`
- `AdaBoostClassifier`

> **Tutorial quirk retained intentionally:** the best model is chosen using test-set `r2_score` (a regression metric), while reported quality uses proper classification metrics (`f1_score`, `precision`, `recall_score`, with `1` / legitimate as the positive class). A new MLflow run is created per training execution. See [WORKFLOW.md](WORKFLOW.md) for details, or inspect `mlflow ui` for the exact metrics of your latest run.

## Local Setup

### Prerequisites

- Python 3.12+ (pinned dependencies in `requirements.txt` require ≥3.12)
- A MongoDB Atlas cluster and its connection URI
- `git`, `curl`; Docker + AWS CLI only for deployment

### 1. Clone and install

```bash
git clone https://github.com/sudeepkumarshahi/phishing-url-detector-mlops.git
cd phishing-url-detector-mlops

python3.12 -m venv venv
source venv/bin/activate
pip install --upgrade pip
pip install -r requirements.txt
```

### 2. Configure environment variables

Copy `.env.example` to `.env` and set at least `MONGO_DB_URL`:

```bash
cp .env.example .env
```

```dotenv
MONGO_DB_URL=mongodb+srv://<user>:<password>@<cluster>.mongodb.net/?retryWrites=true&w=majority
```

`.env` is git-ignored and never baked into the Docker image. If your MongoDB collection is empty, load the raw CSV once (do not rerun on an already populated database):

```bash
python push_data.py
```

### 3. Run the training pipeline

```bash
python main.py
```

This executes all four stages and writes timestamped artifacts under `Artifacts/` plus the serving model pair `final_model/model.pkl` and `final_model/preprocessor.pkl`.

### 4. Start the API and MLflow UI

```bash
uvicorn app:app --host 0.0.0.0 --port 8000
```

In a second terminal, optionally inspect experiment runs:

```bash
mlflow ui --backend-store-uri sqlite:///mlflow.db --port 5000
```

- Swagger UI / uploads: <http://localhost:8000/docs>
- MLflow UI: <http://localhost:5000>

## API Reference

| Method | Path | Description |
| --- | --- | --- |
| `GET` | `/` | Redirects to `/docs` |
| `GET` | `/train` | Runs the full `TrainingPipeline` (including S3 sync) and returns `"Training is successful"` |
| `POST` | `/predict` | Uploads a CSV with the 30 feature columns; returns an HTML table with a `predicted_column` and writes `prediction_output/output.csv` |
| `GET` | `/docs` | Interactive OpenAPI documentation |

`POST /predict` requires both `final_model/preprocessor.pkl` and `final_model/model.pkl` to exist in the working directory.

### Train the model

```bash
curl -X GET http://localhost:8000/train
```

### Predict from a CSV

```bash
curl -X POST "http://localhost:8000/predict" \
  -F "file=@valid_data/test.csv" \
  -o prediction.html
```

Or upload `valid_data/test.csv` through the **Choose File** picker in Swagger UI. The response is an HTML table; the same dataframe is saved to `prediction_output/output.csv` with `predicted_column` values of `0.0` (phishing) or `1.0` (legitimate).

## Configuration & Secrets

### Local `.env`

| Variable | Required | Purpose |
| --- | --- | --- |
| `MONGO_DB_URL` | Yes | MongoDB Atlas connection URI used by ingestion and `app.py` |
| `MLFLOW_TRACKING_URI` | Optional | MLflow tracking URI (defaults to local `mlruns` / `mlflow.db`) |
| `MLFLOW_TRACKING_USERNAME` | Optional | Only if using a remote MLflow server |
| `MLFLOW_TRACKING_PASSWORD` | Optional | Only if using a remote MLflow server |

### GitHub Actions repository secrets

Set these under **Settings → Secrets and variables → Actions**:

| Secret | Example / value |
| --- | --- |
| `AWS_ACCESS_KEY_ID` | IAM access key with ECR + S3 permissions |
| `AWS_SECRET_ACCESS_KEY` | Corresponding secret access key |
| `AWS_REGION` | `ap-southeast-2` (region of your ECR repo and EC2 instance) |
| `AWS_ECR_LOGIN_URI` | `<AWS_ACCOUNT_ID>.dkr.ecr.ap-southeast-2.amazonaws.com` (registry host only) |
| `ECR_REPOSITORY_NAME` | `networkssecurity` |
| `MONGO_DB_URL` | **Raw URI value only** — no `MONGO_DB_URL=` prefix, no quotes, no spaces |
| `MLFLOW_TRACKING_URI` | Tracking URI passed to the container |
| `MLFLOW_TRACKING_USERNAME` | Tracking username |
| `MLFLOW_TRACKING_PASSWORD` | Tracking password |

> A dirty `MONGO_DB_URL` secret (for example one containing `MONGO_DB_URL=`) will crash `app.py` at startup when it initializes `pymongo.MongoClient`.

## CI/CD & AWS Deployment

`.github/workflows/main.yml` triggers on pushes to `main` (excluding `README.md`-only changes):

1. **Continuous Integration** (`ubuntu-latest`) — checkout, Python 3.12 setup, `pip install -r requirements.txt`, `compileall` lint check, `unittest discover` (the MongoDB ping test is skipped unless `MONGO_DB_URL` is set in the job environment).
2. **Continuous Delivery** (`ubuntu-latest`) — configure AWS credentials, log in to ECR, build and push `<account>.dkr.ecr.<region>.amazonaws.com/networkssecurity:latest`.
3. **Continuous Deployment** (`self-hosted`) — on the EC2 runner: log in to ECR, pull `latest`, stop the existing `networksecurity` container, and start a new one:

```bash
docker run -d -p 8080:8000 --ipc=host --restart unless-stopped --name=networksecurity \
  -e AWS_ACCESS_KEY_ID -e AWS_SECRET_ACCESS_KEY -e AWS_REGION \
  -e MONGO_DB_URL -e MLFLOW_TRACKING_URI \
  -e MLFLOW_TRACKING_USERNAME -e MLFLOW_TRACKING_PASSWORD \
  "$IMAGE"
```

### EC2 runner prerequisites

```bash
sudo apt-get update -y && sudo apt-get upgrade -y
curl -fsSL https://get.docker.com -o get-docker.sh
sudo sh get-docker.sh
sudo usermod -aG docker ubuntu
newgrp docker
```

Install the GitHub Actions self-hosted runner in `~/actions-runner`, allow inbound TCP **8080** in the instance's security group, and set the environment secrets above. The API is then reachable at `http://<EC2_PUBLIC_IP>:8080/docs`.

### Docker (standalone)

```bash
docker build -t phishing-detector .
docker run -d -p 8080:8000 --name networksecurity \
  --env-file .env phishing-detector
```

`.dockerignore` excludes `.env`, `venv/`, `mlruns/`, `mlflow.db`, `Artifacts/`, `final_model/`, and `__pycache__/`, so local secrets and model files are **not** baked into the image.

### S3 artifact layout

`TrainingPipeline.run_pipeline()` (called by `GET /train`) syncs to `s3://network1security45/`:

```text
artifact/<timestamp>/        # full Artifacts/ tree
final_model/<timestamp>/     # model.pkl + preprocessor.pkl
```

Because the image does not bundle model weights, sync a trained model pair into a running container before calling `/predict`:

```bash
docker exec -it networksecurity bash
aws s3 sync s3://network1security45/final_model/<timestamp>/ /app/final_model/
```

## Project Structure

```text
.
├── app.py                              # FastAPI service (0.0.0.0:8000)
├── main.py                             # Local 4-stage training entry point
├── push_data.py                        # One-time CSV → MongoDB loader
├── test_mongodb.py                     # MongoDB connectivity check
├── requirements.txt / setup.py         # Pinned dependencies and package metadata
├── Dockerfile / .dockerignore          # Container image and build exclusions
├── .env.example                        # Environment variable template
├── .github/workflows/main.yml          # CI → ECR → self-hosted EC2 CD
├── data_schema/schema.yaml             # Expected column schema (31 columns)
├── Network_Data/phisingData.csv        # Raw dataset
├── valid_data/test.csv                 # 12-row sample for POST /predict
├── templates/table.html                # Prediction results table template
├── images/                             # Stage-by-stage pipeline diagrams
├── networksecurity/
│   ├── cloud/s3_syncer.py              # AWS CLI folder sync helper
│   ├── components/                     # data_ingestion, data_validation,
│   │                                   # data_transformation, model_trainer
│   ├── constant/training_pipeline/     # Paths, thresholds, bucket name
│   ├── entity/                         # Config and artifact dataclasses
│   ├── exception/ & logging/           # Custom exception and logging setup
│   ├── pipeline/                       # TrainingPipeline orchestrator
│   └── utils/                          # I/O, estimator, classification metrics
├── WORKFLOW.md                         # Detailed end-to-end walkthrough
└── WORKFLOW_DIAGRAM.md                 # Mermaid + text pipeline diagrams
```

## Known Limitations

- **MongoDB is read once at ingestion** and treated as the source of truth; subsequent stages consume CSV/NumPy artifacts on disk.
- **No automated startup model sync** — `/predict` requires `final_model/*.pkl` to be present inside the container; redeploys must restore them from S3.
- **Schema check is a tutorial stub** — `validate_number_of_columns()` compares against `len(schema.yaml)` (2 top-level keys) rather than the 31 column entries, and its result is overwritten by the drift status, so validation never blocks the pipeline.
- **Drift detection is report-only** (`report.yaml`); it does not block training or trigger retraining.
- **Classifier selection uses `r2_score`**, kept for tutorial fidelity; reported model quality uses F1/precision/recall.
- **Single self-hosted EC2 runner and unauthenticated API** — suitable for a learning/demo deployment, not a production multi-tenant service.
- **Local MLflow backend** (`sqlite:///mlflow.db` + `mlruns/`) is not shared across machines.

## Troubleshooting

| Symptom | Fix |
| --- | --- |
| `MongoClient` fails / container exits immediately | Check `MONGO_DB_URL` in `.env` or the GitHub secret — raw URI value only, no `MONGO_DB_URL=` prefix or quotes. |
| `/predict` throws "file not found" for `model.pkl` or `preprocessor.pkl` | Run `python main.py` locally, or sync both files from `s3://network1security45/final_model/<timestamp>/` into `/app/final_model/` in the container. |
| Swagger UI shows a text box instead of a file picker | Already patched in `app.py` (`custom_openapi()` strips `contentMediaType` for FastAPI ≥0.129.1); make sure the deployed image includes commit `e87d750` or newer. |
| `numpy` / `scikit-learn` import errors | Use Python 3.12+ and `pip install -r requirements.txt`. |
| README-only push did not redeploy | `.github/workflows/main.yml` ignores `README.md` path changes. |
| No credentials found when calling `/train` on EC2 | Ensure `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `AWS_REGION` are set as GitHub secrets and passed to the container at runtime. |

## Further Reading

- [WORKFLOW.md](WORKFLOW.md) — complete stage-by-stage explanation, artifact tree, and design patterns
- [WORKFLOW_DIAGRAM.md](WORKFLOW_DIAGRAM.md) — clean Mermaid and text diagrams without handwritten notes
