#!/bin/sh
set -eu

# Set default user and group ID
UID=${UID:-33} # Default to www-data (33) if not set
GID=${GID:-33} # Default to www-data (33) if not set

apk --no-cache add shadow
groupmod -g $GID www-data
usermod -u $UID -g $GID www-data
apk del shadow

## Ensure the user exists in the system
#if ! id -u nextcloud-cron &>/dev/null; then
#    addgroup --gid "$GID" nextcloud-cron
#    adduser --disabled-password --gecos "" --uid "$UID" --gid "$GID" nextcloud-cron
#fi

## Ensure the cron directory exists
#mkdir -p /var/spool/cron/crontabs

## Create a cron job that runs every 5 minutes for the specified user
#echo "*/5 * * * * /usr/bin/php -f /var/www/html/cron.php" > /var/spool/cron/crontabs/nextcloud-cron

## Ensure correct permissions for BusyBox cron
#chmod 600 /var/spool/cron/crontabs/root

## Start BusyBox crond in the foreground with logging
#exec crond -f -l 2 -c /var/spool/cron/crontab



# Create a cron job that runs every 5 minutes
#echo "*/5 * * * * nextcloud-cron /usr/bin/php -f /var/www/html/cron.php" > /etc/crontabs/root

# Start cron in the foreground
#exec crond -f -l 2

exec busybox crond -f -L /dev/stdout
