# Network Security Project — Complete End-to-End Workflow

This document explains **what data you have, what type it is, how it moves through every stage of the project, where each file is saved, and why MongoDB is involved**. It follows the actual code in this folder (including the exact paths from the last successful run `Artifacts/12_27_2026_23_27_02/`).

---

## 1. The Big Picture

```
 Network_Data/phisingData.csv  (11,055 rows × 31 columns, on disk — never modified)
        │
        │  push_data.py  (run ONCE)
        │  CSV → list of dicts (JSON-style) → MongoDB BSON documents
        ▼
 MongoDB: sushantbabu100_db / NetworkData  (11,055 docs, read-only afterwards)
        │
        │  main.py  (or GET /train)
        │
        ├─ STAGE 1  DataIngestion        → feature_store/phisingData.csv
        │                                → ingested/train.csv (8,844) + test.csv (2,211)
        │
        ├─ STAGE 2  DataValidation       → validated/train.csv + test.csv
        │                                → drift_report/report.yaml
        │
        ├─ STAGE 3  DataTransformation   → transformed/train.npy + test.npy
        │                                → transformed_object/preprocessing.pkl
        │                                → final_model/preprocessor.pkl
        │
        └─ STAGE 4  ModelTrainer         → MLflow run (metrics + model)
                                         → model_trainer/trained_model/model.pkl
                                         → final_model/model.pkl
                                                     │
                        ┌────────────────────────────┴────────────────────────────┐
                        │                                                         │
              app.py POST /predict                                    (later) S3 sync
              uploaded CSV + final_model/*.pkl                        aws s3 sync → AWS
                        │
                        ▼
              prediction_output/output.csv  (input rows + predicted_column)
              HTML table response at http://localhost:8000/docs
```

**Key mental model:** MongoDB is only the **raw data source**. Once Stage 1 fetches it, the entire training pipeline works on local files. Each stage takes an **Artifact** (paths from the previous stage) and returns a new **Artifact** (paths to its own outputs). That chain is defined in `networksecurity/entity/artifact_entity.py`.

---

## 2. What Data Exists, and What Type Is It?

### 2.1 The original dataset — `Network_Data/phisingData.csv`

| Property | Value |
|---|---|
| Rows | 11,055 (5,849 unique feature combinations — repeated patterns exist in the source data) |
| Columns | 31 = **30 features + 1 target** |
| File type | Plain CSV, ~789 KB |
| Data type of every column | `int64` (integers, mostly values `-1`, `0`, `1`) |
| Target column | `Result` |
| Target values in CSV | `-1` = **phishing**, `1` = **legitimate** |
| Target values used for training | `-1` is converted to `0`, so **0 = phishing, 1 = legitimate** |

It is **not raw URLs or HTML**. It's a pre-engineered tabular dataset of 30 categorical/ordinal website features (each encoded as `-1`, `0`, or `1`), e.g.:

| Feature group | Example columns | What it describes |
|---|---|---|
| URL structure | `having_IP_Address`, `URL_Length`, `Shortining_Service`, `having_At_Symbol`, `double_slash_redirecting`, `Prefix_Suffix`, `having_Sub_Domain` | Suspicious patterns in the URL string |
| Security / domain | `SSLfinal_State`, `Domain_registeration_length`, `age_of_domain`, `DNSRecord`, `HTTPS_token`, `port` | Certificate, domain age, DNS |
| Page content / behaviour | `Favicon`, `Request_URL`, `URL_of_Anchor`, `Links_in_tags`, `SFH`, `Submitting_to_email`, `Abnormal_URL`, `Redirect`, `on_mouseover`, `RightClick`, `popUpWidnow`, `Iframe` | Link structure, forms, scripts, popups |
| Reputation / traffic | `web_traffic`, `Page_Rank`, `Google_Index`, `Links_pointing_to_page`, `Statistical_report` | External trust/traffic signals |

The full column list and declared types are in `data_schema/schema.yaml` (all `int64`). That schema is the contract checked during validation and the exact column order expected at prediction time.

### 2.2 Other data files (don't confuse them)

| File | Rows | Columns | Origin / purpose |
|---|---|---|---|
| `valid_data/test.csv` | 12 | 30 features, **no `Result`** | Small sample copied from the original CSV by the tutorial author; demo input for `POST /predict` |
| `Network_Data/phisingData.csv` | 11,055 | 30 + `Result` | Original dataset; pushed to MongoDB once |
| `Artifacts/<ts>/data_validation/validated/test.csv` | 2,211 (20%) | 30 + `Result` | **Real test split** used to compute `f1_score = 0.9777` |
| `prediction_output/output.csv` | = last upload | 30 + `predicted_column` | Latest `/predict` results; overwritten on every request |

---

## 3. Commands to Run the Project

```bash
cd /home/sus/Documents/networksecurity
source venv/bin/activate

# Only if MongoDB is empty (yours already has 11,055 docs — DO NOT run again):
# python push_data.py

# Step 1 — full training pipeline:
python main.py

# Step 2 — web API (in this terminal, stays running):
python app.py                      # or: uvicorn app:app --reload --reload-exclude 'venv/*'

# Step 3 — optional, in a second terminal, MLflow experiment UI:
mlflow ui --backend-store-uri sqlite:///mlflow.db --default-artifact-root ./mlruns --port 5000
```

Open **http://localhost:8000/docs** → `GET /train` (optional, runs pipeline) and `POST /predict` (upload `valid_data/test.csv`).

---

## 4. Stage-by-Stage Walkthrough

### Stage 0 — Loading data into MongoDB (`push_data.py`)

**Role:** one-time upload of the CSV into MongoDB.

`NetworkDataExtract.csv_to_json_convertor()` (`push_data.py:26-33`):
```python
data = pd.read_csv(file_path)
data.reset_index(drop=True, inplace=True)
records = list(json.loads(data.T.to_json()).values())
```
- Reads the CSV into a DataFrame
- Transposing + `to_json()` + `json.loads(...).values()` produces **one Python dict per row**: `{"having_IP_Address": 1, ..., "Result": -1}`. This is equivalent to `data.to_dict(orient="records")`.
- `insert_data_mongodb()` calls `collection.insert_many(records)` into `sushantbabu100_db.NetworkData` — MongoDB stores each dict as a **BSON document** and adds an `_id: ObjectId` field.

**Verified:** MongoDB contains exactly 11,055 docs matching the CSV row-for-row (multiset match on all 31 values). Only `_id` is extra. The CSV on disk is unchanged.

**Important:** there is no drop/upsert, so running `push_data.py` twice would double the data to 22,110 documents and skew training. Since your data is already loaded, skip it.

---

### Stage 1 — Data Ingestion (`networksecurity/components/data_ingestion.py`)

**Triggered by:** `main.py:19-21` or `TrainingPipeline.start_data_ingestion()` (`training_pipeline.py:39-49`).
**Config:** `DataIngestionConfig` in `entity/config_entity.py:20-36`; constants in `constant/training_pipeline/__init__.py:28-33`.

1. **`export_collection_as_dataframe()` (lines 29-44)** — the *only* place training reads MongoDB:
   ```python
   self.mongo_client = pymongo.MongoClient(MONGO_DB_URL)   # from .env
   collection = self.mongo_client["sushantbabu100_db"]["NetworkData"]
   df = pd.DataFrame(list(collection.find()))              # fetch all 11,055 docs
   if "_id" in df.columns: df = df.drop(columns=["_id"])   # drop Mongo's ID
   df.replace({"na": np.nan}, inplace=True)                # normalize "na" → NaN
   ```
   Result: 11,055 × 31 DataFrame of `int64` columns (or `NaN` if any `"na"` strings existed).

2. **`export_data_into_feature_store()` (lines 48-58)** saves the full fetched data:
   `Artifacts/<ts>/data_ingestion/feature_store/phisingData.csv` (789,147 bytes) — a frozen snapshot of MongoDB for this run.

3. **`split_data_as_train_test()` (lines 60-88)** does an **80/20 random split** (`TRAIN_TEST_SPLIT_RATION = 0.2`, no random_state, no stratification):
   - `Artifacts/<ts>/data_ingestion/ingested/train.csv` — 8,844 rows
   - `Artifacts/<ts>/data_ingestion/ingested/test.csv` — 2,211 rows

4. Returns `DataIngestionArtifact(trained_file_path, test_file_path)` — just two path strings passed to Stage 2.

---

### Stage 2 — Data Validation (`networksecurity/components/data_validation.py`)

**Triggered by:** `main.py:24-27` / `TrainingPipeline.start_data_validation()`.

1. Reads the ingested `train.csv` and `test.csv`.
2. **`validate_number_of_columns()`** checks each has exactly `len(data_schema/schema.yaml)` = **31 columns**. (Note: it checks count only, not column names or dtypes.)
3. **`detect_dataset_drift(base_df=train, current_df=test, threshold=0.05)`** runs the **Kolmogorov–Smirnov two-sample test (`ks_2samp`)** on every column and writes a p-value + `drift_status` per column to:
   `Artifacts/<ts>/data_validation/drift_report/report.yaml`
4. Copies both DataFrames unchanged to:(venv) sus@pop-os:~/Documents/networksecurity$ python app.py
NetworkSecurity
Artifacts
INFO:     Started server process [1246]
INFO:     Waiting for application startup.
INFO:     Application startup complete.
INFO:     Uvicorn running on http://localhost:8000 (Press CTRL+C to quit)
INFO:     ::1:49572 - "GET / HTTP/1.1" 307 Temporary Redirect
INFO:     ::1:49572 - "GET /docs HTTP/1.1" 200 OK
INFO:     ::1:49572 - "GET /openapi.json HTTP/1.1" 200 OK
INFO:     127.0.0.1:33620 - "GET /health HTTP/1.1" 404 Not Found
INFO:     127.0.0.1:49442 - "GET /health HTTP/1.1" 404 Not Found
having_IP_Address              1
URL_Length                    -1
Shortining_Service             1
having_At_Symbol               1
double_slash_redirecting       1
Prefix_Suffix                 -1
having_Sub_Domain              1
SSLfinal_State                 1
Domain_registeration_length    1
Favicon                        1
port                           1
HTTPS_token                   -1
Request_URL                   -1
URL_of_Anchor                  1
Links_in_tags                  1
SFH                            0
Submitting_to_email            1
Abnormal_URL                   1
Redirect                       0
on_mouseover                   1
RightClick                     1
popUpWidnow                    1
Iframe                         1
age_of_domain                  1
DNSRecord                      1
web_traffic                   -1
Page_Rank                     -1
Google_Index                   1
Links_pointing_to_page         1
Statistical_report             1
Name: 0, dtype: int64
[Parallel(n_jobs=1)]: Done  49 tasks      | elapsed:    0.0s
[Parallel(n_jobs=1)]: Done 128 out of 128 | elapsed:    0.0s finished
[1. 1. 0. 1. 1. 1. 1. 0. 1. 0. 1. 0.]
0     1.0
1     1.0
2     0.0
3     1.0
4     1.0
5     1.0
6     1.0
7     0.0
8     1.0
9     0.0
10    1.0
11    0.0
Name: predicted_column, dtype: float64
INFO:     ::1:33346 - "POST /predict HTTP/1.1" 200 OK
INFO:     127.0.0.1:35134 - "GET /health HTTP/1.1" 404 Not Found
having_IP_Address              1
URL_Length                    -1
Shortining_Service             1
having_At_Symbol               1
double_slash_redirecting       1
Prefix_Suffix                 -1
having_Sub_Domain              1
SSLfinal_State                 1
Domain_registeration_length    1
Favicon                        1
port                           1
HTTPS_token                   -1
Request_URL                   -1
URL_of_Anchor                  1
Links_in_tags                  1
SFH                            0
Submitting_to_email            1
Abnormal_URL                   1
Redirect                       0
on_mouseover                   1
RightClick                     1
popUpWidnow                    1
Iframe                         1
age_of_domain                  1
DNSRecord                      1
web_traffic                   -1
Page_Rank                     -1
Google_Index                   1
Links_pointing_to_page         1
Statistical_report             1
Name: 0, dtype: int64
[Parallel(n_jobs=1)]: Done  49 tasks      | elapsed:    0.0s
[Parallel(n_jobs=1)]: Done 128 out of 128 | elapsed:    0.0s finished
[1. 1. 0. 1. 1. 1. 1. 0. 1. 0. 1. 0.]
0     1.0
1     1.0
2     0.0
3     1.0
4     1.0
5     1.0
6     1.0
7     0.0
8     1.0
9     0.0
10    1.0
11    0.0
Name: predicted_column, dtype: float64
INFO:     ::1:57446 - "POST /predict HTTP/1.1" 200 OK
INFO:     127.0.0.1:54738 - "GET /health HTTP/1.1" 404 Not Found
having_IP_Address              1
URL_Length                    -1
Shortining_Service             1
having_At_Symbol               1
double_slash_redirecting       1
Prefix_Suffix                 -1
having_Sub_Domain              1
SSLfinal_State                 1
Domain_registeration_length    1
Favicon                        1
port                           1
HTTPS_token                   -1
Request_URL                   -1
URL_of_Anchor                  1
Links_in_tags                  1
SFH                            0
Submitting_to_email            1
Abnormal_URL                   1
Redirect                       0
on_mouseover                   1
RightClick                     1
popUpWidnow                    1
Iframe                         1
age_of_domain                  1
DNSRecord                      1
web_traffic                   -1
Page_Rank                     -1
Google_Index                   1
Links_pointing_to_page         1
Statistical_report             1
Name: 0, dtype: int64
[Parallel(n_jobs=1)]: Done  49 tasks      | elapsed:    0.0s
[Parallel(n_jobs=1)]: Done 128 out of 128 | elapsed:    0.0s finished
[1. 1. 0. 1. 1. 1. 1. 0. 1. 0. 1. 0.]
0     1.0
1     1.0
2     0.0
3     1.0
4     1.0
5     1.0
6     1.0
7     0.0
8     1.0
9     0.0
10    1.0
11    0.0
Name: predicted_column, dtype: float64
INFO:     ::1:33554 - "POST /predict HTTP/1.1" 200 OK
INFO:     127.0.0.1:46294 - "GET /health HTTP/1.1" 404 Not Found
INFO:     127.0.0.1:42918 - "GET /health HTTP/1.1" 404 Not Found
INFO:     127.0.0.1:50142 - "GET /health HTTP/1.1" 404 Not Found
INFO:     127.0.0.1:53394 - "GET /health HTTP/1.1" 404 Not Found
INFO:     127.0.0.1:40084 - "GET /health HTTP/1.1" 404 Not Found
INFO:     127.0.0.1:45694 - "GET /health HTTP/1.1" 404 Not Found
INFO:     127.0.0.1:38808 - "GET /health HTTP/1.1" 404 Not Found
INFO:     127.0.0.1:50940 - "GET /health HTTP/1.1" 404 Not Found
INFO:     127.0.0.1:49724 - "GET /health HTTP/1.1" 404 Not Found
INFO:     127.0.0.1:53930 - "GET /health HTTP/1.1" 404 Not Found
INFO:     127.0.0.1:36244 - "GET /health HTTP/1.1" 404 Not Found
INFO:     127.0.0.1:47700 - "GET /health HTTP/1.1" 404 Not Found
INFO:     127.0.0.1:50786 - "GET /health HTTP/1.1" 404 Not Found
INFO:     127.0.0.1:47424 - "GET /health HTTP/1.1" 404 Not Found
INFO:     127.0.0.1:40570 - "GET /health HTTP/1.1" 404 Not Found
INFO:     127.0.0.1:51552 - "GET /health HTTP/1.1" 404 Not Found
INFO:     127.0.0.1:59838 - "GET /health HTTP/1.1" 404 Not Found
INFO:     127.0.0.1:59016 - "GET /health HTTP/1.1" 404 Not Found
INFO:     127.0.0.1:37498 - "GET /health HTTP/1.1" 404 Not Found
INFO:     127.0.0.1:38768 - "GET /health HTTP/1.1" 404 Not Found

   - `Artifacts/<ts>/data_validation/validated/train.csv`
   - `Artifacts/<ts>/data_validation/validated/test.csv`

5. Returns `DataValidationArtifact(validation_status, valid_train_file_path, valid_test_file_path, ..., drift_report_file_path)`.

Even if drift is detected, the tutorial code still writes the validated files and continues — the status is only reported in the artifact.

---

### Stage 3 — Data Transformation (`networksecurity/components/data_transformation.py`)

**Triggered by:** `main.py:30-33` / `TrainingPipeline.start_data_transformation()`.

1. Reads validated `train.csv` and `test.csv`.
2. Splits features and label, and **remaps the target** (`lines 70-77`):
   ```python
   input_feature_train_df  = train_df.drop(columns=["Result"])     # 30 columns
   target_feature_train_df = train_df["Result"].replace(-1, 0)     # -1 → 0
   ```
   Same for test. **This is why predictions are 0/1 while the CSV has -1/1.**
3. Builds the preprocessor (`lines 37-59`): a `Pipeline([("imputer", KNNImputer(missing_values=np.nan, n_neighbors=3, weights="uniform"))])`. It only fills missing values — no scaling or encoding, because all features are already numeric `-1/0/1`.
4. **`preprocessor.fit(input_feature_train_df)`** — fit on **train only**, then `transform()` on both train and test (prevents data leakage).
5. Re-attaches the target as the last column with `np.c_[transformed_features, target]` and saves NumPy arrays:
   - `Artifacts/<ts>/data_transformation/transformed/train.npy` — shape `(8844, 31)`, 2,193,440 bytes
   - `Artifacts/<ts>/data_transformation/transformed/test.npy` — shape `(2211, 31)`, 548,456 bytes
6. Saves the fitted preprocessor via `pickle.dump` (`utils/main_utils/utils.py:44-52`) to **two places**:
   - `Artifacts/<ts>/data_transformation/transformed_object/preprocessing.pkl`
   - `final_model/preprocessor.pkl` (2,389,143 bytes — used by `app.py`)

7. Returns `DataTransformationArtifact(transformed_object_file_path, transformed_train_file_path, transformed_test_file_path)`.

---

### Stage 4 — Model Training (`networksecurity/components/model_trainer.py`)

**Triggered by:** `main.py:38-40` / `TrainingPipeline.start_model_trainer()`.

1. `initiate_model_trainer()` loads `train.npy`, `test.npy` and slices:
   ```python
   x_train, y_train = train_arr[:, :-1], train_arr[:, -1]   # 30 features, 1 label
   x_test,  y_test  = test_arr[:, :-1],  test_arr[:, -1]
   ```
2. `train_model()` defines **5 classifiers** and hyperparameter grids:
   - `RandomForestClassifier` (`n_estimators`: 8, 16, 32, 128, 256)
   - `DecisionTreeClassifier` (`criterion`: gini, entropy, log_loss)
   - `GradientBoostingClassifier` (learning_rate × subsample × n_estimators)
   - `LogisticRegression` (defaults)
   - `AdaBoostClassifier` (learning_rate × n_estimators)
3. `evaluate_models()` (`utils/main_utils/utils.py:77-103`) runs **GridSearchCV(cv=3)** on `X_train` for each model, refits on full `X_train`, and scores with `r2_score` on the test set to pick the winner.
   > Tutorial quirk: `r2_score` is a regression metric used here to choose among classifiers. It's left as-is to stay faithful to the tutorial. Final quality is reported with classification metrics instead.
4. `get_classification_score()` (`utils/ml_utils/metric/classification_metric.py`) computes **f1, precision, recall** on both train and test predictions of the best model.
   Your last run: `train_f1_score 0.9904`, `f1_score 0.9777`, `precision 0.9720`, `recall_score 0.9834`.
5. **`track_mlflow()` (lines 42-58)** logs to a single run in MLflow's `Default` experiment:
   - `train_f1_score`, `train_precision`, `train_recall_score`
   - `f1_score`, `precision`, `recall_score`
   - the model artifact via `mlflow.sklearn.log_model(..., skops_trusted_types=["sklearn.tree._tree.Tree"])`
   - Tracking store: `sqlite:///mlflow.db`, artifacts in `mlruns/` (or `MLFLOW_TRACKING_URI` in `.env`). No DagsHub.
6. **Saving pickle files** (all via `save_object` → `pickle.dump`):
   - `Artifacts/<ts>/model_trainer/trained_model/model.pkl` (78 bytes) — `NetworkModel(preprocessor, best_model)` wrapper object; basically a small pointer/reference object, not the trained weights
   - **`final_model/model.pkl` (18,805,497 bytes)** — the actual best classifier (this is what `/predict` loads)
   - **`final_model/preprocessor.pkl`** — written in Stage 3
   - These two `final_model/` files are **overwritten on every run** and must always come from the *same* run.

7. Returns `ModelTrainerArtifact(trained_model_file_path, train_metric_artifact, test_metric_artifact)`.

---

### Stage 5 — Prediction API (`app.py`)

1. At startup, `app.py:27-33` creates a `pymongo.MongoClient` using `MONGO_DB_URL` and a `collection` handle — **unused** at prediction time (tutorial boilerplate), but `MONGO_DB_URL` must be set.
2. `GET /` → redirects to `/docs` (Swagger UI).
3. `GET /train` → runs `TrainingPipeline().run_pipeline()`, then also calls `sync_artifact_dir_to_s3()` and `sync_saved_model_dir_to_s3()` (locally this just prints `aws: not found`).
4. `POST /predict` (`app.py:62-83`):
   ```python
   df = pd.read_csv(file.file)                       # uploaded CSV, 30 feature columns
   preprocesor = load_object("final_model/preprocessor.pkl")
   final_model = load_object("final_model/model.pkl")
   network_model = NetworkModel(preprocessor=preprocesor, model=final_model)
   y_pred = network_model.predict(df)                # transform → model.predict
   df['predicted_column'] = y_pred                   # 0.0 = phishing, 1.0 = legitimate
   df.to_csv('prediction_output/output.csv')
   table_html = df.to_html(classes='table table-striped')
   return templates.TemplateResponse(request, "table.html", {"table": table_html})
   ```
   `NetworkModel.predict` (`utils/ml_utils/model/estimator.py`) is just two lines: `self.preprocessor.transform(x)` then `self.model.predict(x_transform)`. Uploaded CSV must have the **same 30 columns in the same order** as `data_schema/schema.yaml` (no `Result` needed).

---

### Stage 6 — AWS sync (later tutorial lessons, not active locally)

`TrainingPipeline.run_pipeline()` (used by `/train`, not `main.py`) ends with:
- `sync_artifact_dir_to_s3()` → `aws s3 sync Artifacts/<ts> s3://netwworksecurity/artifact/<ts>`
- `sync_saved_model_dir_to_s3()` → `aws s3 sync final_model s3://netwworksecurity/final_model/<ts>`

`networksecurity/cloud/s3_syncer.py` uses `os.system("aws s3 sync ...")`. Locally, with no AWS CLI configured, this is harmless. ECR/S3/EC2 deployment comes in the later tutorial sections.

---

## 5. Actual Artifact Tree From the Last Run

```
Artifacts/12_27_2026_23_27_02/
├── data_ingestion/
│   ├── feature_store/phisingData.csv          789,147 B   (11,055 rows from MongoDB)
│   └── ingested/
│       ├── train.csv                          631,261 B   (8,844 rows)
│       └── test.csv                           158,313 B   (2,211 rows)
├── data_validation/
│   ├── validated/
│   │   ├── train.csv                          631,261 B
│   │   └── test.csv                           158,313 B
│   └── drift_report/report.yaml                 1,902 B   (KS test per column)
├── data_transformation/
│   ├── transformed/
│   │   ├── train.npy                        2,193,440 B   (8844 × 31)
│   │   └── test.npy                           548,456 B   (2211 × 31)
│   ├── transformed_object/preprocessing.pkl 2,389,143 B
│   └── (KNNImputer pipeline)
└── model_trainer/
    └── trained_model/model.pkl                     78 B   (NetworkModel wrapper)

final_model/
├── model.pkl                               18,805,497 B   (best classifier — overwritten each run)
└── preprocessor.pkl                         2,389,143 B   (KNNImputer — overwritten each run)

mlflow.db                                               (experiment metadata / metrics)
mlruns/                                                 (logged model artifacts)
prediction_output/output.csv                            (latest /predict result)
valid_data/test.csv                                     (12-row demo input)
```

---

## 6. How to Approach / Understand / Debug This Project

### Follow the artifact chain
Every stage is independent and communicates **only through file paths** stored in dataclasses (`entity/artifact_entity.py`) and computed by `entity/config_entity.py`. To understand any stage, look at:
1. its `Config` (where outputs go),
2. its `initiate_*` method (what it reads and writes),
3. the `Artifact` it returns.

### Verify each stage yourself
| Question | Check |
|---|---|
| Did the data reach MongoDB correctly? | Count docs (`11,055`) and compare a few rows with `Network_Data/phisingData.csv` |
| Did ingestion split correctly? | `train.csv` 8,844 + `test.csv` 2,211 = 11,055 rows, 31 columns |
| Is there drift? | Open `data_validation/drift_report/report.yaml` (p-values < 0.05 = drift flagged) |
| Are features and label aligned? | `train.npy` has 31 columns: first 30 = features, last = `0/1` label |
| Are the saved pickles from the same run? | `final_model/model.pkl` and `final_model/preprocessor.pkl` timestamps should match |
| Which model performed best? | Check the MLflow run in `mlflow ui` (`train_*` vs test metrics) |
| Are predictions right? | Upload `valid_data/test.csv`; compare `predicted_column` with `Result` in `phisingData.csv` (0 ↔ -1, 1 ↔ 1) |

### Design patterns used in the tutorial
- **MongoDB as raw data store** — decouples data from local files; enables training from any machine (EC2).
- **Feature store snapshot** — `feature_store/phisingData.csv` freezes the exact data used for a run.
- **Timestamped artifacts** — every `main.py` run creates `Artifacts/<MM_DD_YYYY_HH_MM_SS>/` so runs never collide.
- **Fit-on-train-only** — imputer fitted on train, then applied to test; avoids leakage.
- **Artifacts vs final_model** — experiment history lives in `Artifacts/`; only the latest production pair lives in `final_model/`.
- **MLflow tracking** — one run per training execution in `Default` experiment, local SQLite store, no external service required.

### Known tutorial quirks (intentionally kept as-is)
1. `evaluate_models()` selects classifiers with `r2_score` (regression metric) — reported metrics are proper f1/precision/recall.
2. `push_data.py` has no deduplication — don't run it twice.
3. `app.py` creates a MongoDB client it never uses at prediction time.
4. `/predict` has debug `print()` statements and returns HTML even though Swagger documents `application/json`.
5. `get_data_transformer_object` is decorated `@staticmethod` but takes `cls` — works because it doesn't use `self`/`cls`.
6. `DataValidation` checks column *count*, not exact column names/types.
7. `s3_syncer.py` uses `os.system`, so `/train` prints `aws: not found` locally.

---

## 7. Quick File Reference

| File | Role |
|---|---|
| `push_data.py` | One-time CSV → MongoDB upload |
| `.env` / `.env.example` | `MONGO_DB_URL` (secret) and optional local MLflow / AWS settings |
| `main.py` | Local training entry point (Stages 1–4) |
| `app.py` | FastAPI server (`/`, `/train`, `/predict`) |
| `data_schema/schema.yaml` | Expected 31 column names and `int64` types |
| `networksecurity/constant/training_pipeline/__init__.py` | DB/collection names, `Result` target, 0.2 split, paths, bucket name |
| `networksecurity/entity/config_entity.py` | Computes all output paths for a run |
| `networksecurity/entity/artifact_entity.py` | Dataclasses passed between stages |
| `networksecurity/pipeline/training_pipeline.py` | Orchestrator used by `/train` (+ S3 sync) |
| `networksecurity/components/data_ingestion.py` | MongoDB fetch, feature store, 80/20 split |
| `networksecurity/components/data_validation.py` | Column count + KS drift report |
| `networksecurity/components/data_transformation.py` | `-1→0`, KNNImputer, `.npy` arrays, preprocessor pickle |
| `networksecurity/components/model_trainer.py` | GridSearchCV, metrics, MLflow, model pickles |
| `networksecurity/utils/main_utils/utils.py` | YAML, pickle, `.npy`, `evaluate_models` |
| `networksecurity/utils/ml_utils/model/estimator.py` | `NetworkModel.predict()` used by `/predict` |
| `networksecurity/utils/ml_utils/metric/classification_metric.py` | f1, precision, recall |
| `networksecurity/cloud/s3_syncer.py` | `aws s3 sync` wrapper (AWS stage) |
| `valid_data/test.csv` | 12-row demo CSV for `/predict` |
| `prediction_output/output.csv` | Prediction results from last `/predict` |
