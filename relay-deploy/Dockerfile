FROM python:3.12-slim

WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt
COPY app.py .

ENV PORT=8787
EXPOSE 8787
CMD ["sh", "-c", "python app.py --host 0.0.0.0 --port ${PORT}"]
