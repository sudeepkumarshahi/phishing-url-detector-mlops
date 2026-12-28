### Network Security Projects For Phising Data

Requires Python 3.12+. Install dependencies with `pip install -r requirements.txt`, set `MONGO_DB_URL` (and optionally the `MLFLOW_*` variables) in `.env`, then run `uvicorn app:app --host 0.0.0.0 --port 8000`. The API serves on port 8000; CI publishes it on host port 8080.

Setup github secrets:
AWS_ACCESS_KEY_ID=

AWS_SECRET_ACCESS_KEY=

AWS_REGION = us-east-1

AWS_ECR_LOGIN_URI = <AWS_ACCOUNT_ID>.dkr.ecr.us-east-1.amazonaws.com/networkssecurity
ECR_REPOSITORY_NAME = networkssecurity

MONGO_DB_URL =
MLFLOW_TRACKING_URI =
MLFLOW_TRACKING_USERNAME =
MLFLOW_TRACKING_PASSWORD =


Docker Setup In EC2 commands to be Executed
#optinal

sudo apt-get update -y

sudo apt-get upgrade

#required

curl -fsSL https://get.docker.com -o get-docker.sh

sudo sh get-docker.sh

sudo usermod -aG docker ubuntu

newgrp docker