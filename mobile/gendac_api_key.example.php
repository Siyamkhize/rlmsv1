<?php
/**
 * Gendac shared API key configuration.
 *
 * HOW TO USE:
 * 1. Copy this file to one level ABOVE the web root so it is not publicly
 *    accessible, e.g.:  /var/www/gendac_api_key.php
 * 2. Replace 'REPLACE_WITH_YOUR_SECRET_KEY' with the agreed secret.
 * 3. Update the $config_file path in mobile/verify_session.php to match.
 *
 * Alternatively, set the GENDAC_API_KEY environment variable in your
 * server config (Apache VirtualHost, Nginx fastcgi_param, etc.) which
 * is the preferred approach and requires no file at all.
 *
 * NEVER commit the real key to source control.
 * NEVER log the key value.
 */

$GENDAC_API_KEY = 'REPLACE_WITH_YOUR_SECRET_KEY';
