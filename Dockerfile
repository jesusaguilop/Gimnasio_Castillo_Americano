# ============================================================
#  Gimnasio Castillo Americano — imagen de producción
# ============================================================
#  Reemplaza a `php -S`, que es el servidor de DESARROLLO de PHP:
#  atiende UNA petición a la vez. Con 30 padres consultando boletines
#  al mismo tiempo, el nº 30 espera a que terminen los 29 anteriores.
#
#  Apache (mpm_prefork del contenedor oficial) atiende ~150 peticiones
#  concurrentes y además sirve el CSS/las imágenes sin pasar por PHP,
#  y respeta el .htaccess (que es lo que protege .env, /src, /config
#  y los boletines en PDF — con `php -S` ese archivo se IGNORA).
# ============================================================

FROM php:8.3-apache

# Extensiones que usa el proyecto: PostgreSQL (Neon), GD y zip para
# los PDF de dompdf, intl/mbstring para el texto con acentos.
# apt-get upgrade: parches de seguridad del sistema en cada build
RUN apt-get update && apt-get upgrade -y --no-install-recommends \
    && apt-get install -y --no-install-recommends \
        libpq-dev libzip-dev libpng-dev libjpeg62-turbo-dev libfreetype6-dev \
    && docker-php-ext-configure gd --with-jpeg --with-freetype \
    && docker-php-ext-install -j"$(nproc)" pdo_pgsql pgsql gd zip calendar \
    && a2enmod rewrite headers expires deflate \
    && rm -rf /var/lib/apt/lists/*

# Ajustes de PHP para producción
RUN { \
        echo 'expose_php = Off'; \
        echo 'display_errors = Off'; \
        echo 'log_errors = On'; \
        echo 'error_log = /dev/stderr'; \
        echo 'memory_limit = 256M'; \
        echo 'upload_max_filesize = 12M'; \
        echo 'post_max_size = 12M'; \
        echo 'max_execution_time = 60'; \
        echo 'opcache.enable = 1'; \
        echo 'opcache.memory_consumption = 128'; \
        echo 'opcache.max_accelerated_files = 10000'; \
        echo 'opcache.validate_timestamps = 0'; \
        echo 'session.cookie_httponly = 1'; \
        echo 'session.cookie_samesite = Lax'; \
        echo 'session.use_strict_mode = 1'; \
    } > /usr/local/etc/php/conf.d/zz-gca.ini

WORKDIR /var/www/html

# Primero solo los manifiestos, para que el caché de capas no reinstale
# las dependencias cada vez que cambia un .php
COPY composer.json composer.lock ./

COPY --from=composer:2 /usr/bin/composer /usr/bin/composer
# dompdf (boletines) y PHPMailer vienen de aquí. "composer audit" deja en el
# log del build si alguna dependencia tiene una vulnerabilidad publicada.
RUN composer install --no-dev --no-scripts --no-autoloader --prefer-dist --no-interaction \
    && (composer audit --no-dev --locked --no-interaction || echo "AVISO DE SEGURIDAD: revisar dependencias (composer audit)")

COPY . .

RUN composer dump-autoload --no-dev --optimize \
    && chown -R www-data:www-data /var/www/html \
    && mkdir -p assets/uploads/boletines assets/uploads/docentes assets/uploads/noticias \
    && chown -R www-data:www-data assets/uploads

# .htaccess necesita AllowOverride para que sus reglas apliquen
RUN printf '%s\n' \
    '<Directory /var/www/html>' \
    '    Options -Indexes +FollowSymLinks' \
    '    AllowOverride All' \
    '    Require all granted' \
    '</Directory>' \
    'ServerTokens Prod' \
    'ServerSignature Off' \
    'TraceEnable Off' \
    '<IfModule mpm_prefork_module>' \
    '    MaxConnectionsPerChild 500' \
    '</IfModule>' \
    'KeepAliveTimeout 3' \
    > /etc/apache2/conf-available/gca.conf \
    && a2enconf gca

# Railway inyecta $PORT; Apache viene fijado al 80.
# El volumen se monta encima de assets/uploads al arrancar (vacío y de root),
# así que las subcarpetas y los permisos se rehacen aquí y no en el build.
# En Railway aparece más de un MPM habilitado y Apache se niega a arrancar;
# mod_php exige prefork, así que se dejan fuera event y worker.
CMD ["sh", "-c", "\
    rm -f /etc/apache2/mods-enabled/mpm_event.* /etc/apache2/mods-enabled/mpm_worker.* && \
    ln -sf ../mods-available/mpm_prefork.load /etc/apache2/mods-enabled/mpm_prefork.load && \
    ln -sf ../mods-available/mpm_prefork.conf /etc/apache2/mods-enabled/mpm_prefork.conf && \
    mkdir -p assets/uploads/boletines assets/uploads/docentes assets/uploads/noticias && \
    chown -R www-data:www-data assets/uploads && \
    sed -i \"s/^Listen 80$/Listen ${PORT:-80}/\" /etc/apache2/ports.conf && \
    sed -i \"s/:80>/:${PORT:-80}>/\" /etc/apache2/sites-available/000-default.conf && \
    exec apache2-foreground"]
