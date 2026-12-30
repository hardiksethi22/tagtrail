FROM python:3.12-slim

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    TAGTRAIL_HOST=0.0.0.0 \
    TAGTRAIL_PORT=8787 \
    TAGTRAIL_DATA_DIR=/data

RUN useradd --create-home --uid 10001 tagtrail && \
    mkdir -p /data && chown 10001:10001 /data && chmod 700 /data

WORKDIR /app

COPY worker/requirements.in /app/worker/requirements.in
RUN pip install --no-cache-dir -r /app/worker/requirements.in && \
    pip uninstall -y pyinstaller || true

COPY worker /app/worker
COPY vendor /app/vendor
COPY self-host /app/self-host
COPY LICENSE /app/LICENSE

RUN chown -R 10001:10001 /app

USER 10001
VOLUME ["/data"]
EXPOSE 8787

HEALTHCHECK --interval=30s --timeout=5s --start-period=10s --retries=3 \
    CMD python -c "import urllib.request; urllib.request.urlopen('http://127.0.0.1:8787/healthz', timeout=3)"

CMD ["python", "/app/self-host/server.py"]
