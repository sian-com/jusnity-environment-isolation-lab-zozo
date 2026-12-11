FROM python:3.12-slim

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1

WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt \
    && useradd --system --uid 10001 --no-create-home labapp

COPY dev_portal.py cloud_api.py ./

USER 10001
EXPOSE 8000
# 実行するアプリは docker-compose.yml の command で選ぶ（dev_portal.py / cloud_api.py）
CMD ["python3", "-u", "dev_portal.py"]
