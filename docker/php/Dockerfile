# PHP de linha de comando com as extensões usadas nos exemplos em php/:
# PDO (PostgreSQL e MySQL), mongodb, redis e memcached.
FROM php:8.4-cli

RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      libpq-dev libmemcached-dev zlib1g-dev libssl-dev git unzip \
 && docker-php-ext-install pdo_pgsql pdo_mysql pcntl \
 && pecl install redis memcached mongodb \
 && docker-php-ext-enable redis memcached mongodb \
 && rm -rf /var/lib/apt/lists/* /tmp/pear

COPY --from=composer:2 /usr/bin/composer /usr/bin/composer

WORKDIR /repo
