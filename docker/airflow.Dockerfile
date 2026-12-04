FROM apache/airflow:2.11.0-python3.12
RUN pip install --no-cache-dir vertica-python==1.4.0
