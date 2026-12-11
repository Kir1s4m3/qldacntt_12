FROM php:8.2-apache-bookworm

ENV PORT=10000
WORKDIR /var/www/photorain

COPY deploy/apache.conf /etc/apache2/sites-available/000-default.conf
RUN echo 'Listen 0.0.0.0:${PORT}' > /etc/apache2/ports.conf \
    && a2enmod rewrite \
    && a2disconf other-vhosts-access-log \
    && cp "$PHP_INI_DIR/php.ini-production" "$PHP_INI_DIR/php.ini" \
    && printf '%s\n' 'upload_max_filesize=25M' 'post_max_size=32M' > "$PHP_INI_DIR/conf.d/uploads.ini" \
    && php -r 'exit(extension_loaded("curl") && extension_loaded("fileinfo") && extension_loaded("openssl") ? 0 : 1);'

COPY app/ app/
COPY core/ core/
COPY config/config.php config/config.php
COPY public/ public/
COPY scripts/cleanup-expired-photos.php scripts/cleanup-expired-photos.php
RUN apache2ctl configtest

EXPOSE 10000
CMD ["apache2-foreground"]
