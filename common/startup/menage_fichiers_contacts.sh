#!/bin/bash

# Imports et exports de contacts : rien ne reste plus longtemps que nécessaire,
# ces fichiers contiennent des données personnelles. Lancé avec le compte du
# site, au démarrage du conteneur cron puis chaque nuit.
cd /var/www/html || exit 0

# Demandes d'export de plus de 24 h : abandonnées. Les tâches passent toutes les
# 3 minutes, une demande aussi vieille est bloquée ou date d'avant ces tâches.
php bin/console dbal:run-sql --no-ansi \
  "DELETE FROM contact_export_scheduler WHERE scheduled_datetime < UTC_TIMESTAMP() - INTERVAL 1 DAY" > /dev/null \
  || echo "menage : demandes d'export non nettoyées (non bloquant)."

# Exports prêts : 7 jours (réglage clear_export_files_after_days du moteur).
php bin/console mautic:contacts:cleanup_exported_files --no-ansi \
  || echo "menage : fichiers d'export non nettoyés (non bloquant)."

# Imports : le moteur efface le fichier d'un import terminé. Restent ceux
# qu'on n'a jamais lancés ou qui ont échoué, effacés après 7 jours.
if [ -d var/import/ ]; then
  find var/import/ -type f -mtime +7 -delete
fi
exit 0
