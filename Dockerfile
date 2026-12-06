FROM python:3.11-slim

# Install CLI tools, Postgres client and cron
RUN apt-get update && apt-get install -y --no-install-recommends \
    curl \
    jq \
    gawk \
    sed \
    grep \
    postgresql-client \
    cron \
    util-linux \
    git \
    && rm -rf /var/lib/apt/lists/*

# Set working directory and install dependencies
WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

# Copy project files, make scripts executable, give cron required permissions
COPY . .
RUN chmod +x /app/scripts/*.sh && cp /app/cron/crontab /etc/cron.d/ripe-pipeline && chmod 0644 /etc/cron.d/ripe-pipeline

# Run cron so the container stays active and executes scheduled jobs
CMD ["cron", "-f"]
