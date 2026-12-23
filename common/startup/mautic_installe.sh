#!/bin/bash

# Code de sortie 0 si le moteur est installé. local.php est un fichier PHP que
# le site peut écrire : on le lit donc avec le compte du site, jamais en root.
su -s /bin/bash "$MAUTIC_WWW_USER" -c 'php -r '\''$f=$argv[1]; is_file($f) && include $f; exit(!empty($parameters["db_driver"]) && !empty($parameters["site_url"]) ? 0 : 1);'\'' "$MAUTIC_VOLUME_CONFIG/local.php"'
