# Python 3.12 matches requirements.txt (numpy/scikit-learn/scipy require >=3.12)
FROM python:3.12-slim-bookworm

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1

WORKDIR /app

# awscli is needed by /train's S3 sync
RUN apt-get update \
    && apt-get install -y --no-install-recommends awscli \
    && rm -rf /var/lib/apt/lists/*

# Copy requirements first so pip layer is cached when only app code changes
COPY requirements.txt ./requirements.txt
RUN pip install --no-cache-dir -r requirements.txt

# .dockerignore keeps .env, venv/, mlruns/, Artifacts/ and local final_model/ out
COPY . .
RUN mkdir -p /app/final_model /app/prediction_output

EXPOSE 8000
CMD ["python3", "app.py"]
