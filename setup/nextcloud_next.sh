#!/bin/bash
# Nextcloud Installation & Upgrading Script
##########################

source setup/functions.sh # load our functions
source /etc/mailinabox.conf # load global vars
source tools/hash_cache.sh # load hashes

# ### Installing Nextcloud

echo "Installing Nextcloud Core & Apps (contacts / calendars / user_external)..."

# ### Installation Overview
#
# Nextcloud Core
# --------------
# * See https://nextcloud.com/changelog for the latest version.
# * Check https://docs.nextcloud.com/server/latest/admin_manual/installation/system_requirements.html
#   for whether it supports the version of PHP available on this machine.
# * Since Nextcloud only supports upgrades from consecutive major versions,
#   we automatically install intermediate versions.
# * We exclusively use the tools/hash_cache.sh script to coorindate the
#   installation & upgrade process.
#
# Nextcloud Apps
# --------------
# * Find the most recent tag that is compatible with the Nextcloud version above by:
#   https://github.com/nextcloud-releases/contacts/tags
#   https://github.com/nextcloud-releases/calendar/tags
#   https://github.com/nextcloud/user_external/tags
# * Again, we coordinate the installation & upgrade process using the tools/hash_cache.sh
#   script, matching compatible versions of the apps with the core installation
#
# Legacy Code Considerations
# --------------
# * Legacy owncloud versions were never deployed on MiaB 22.04 versions
# * We are not using the old php PPA on Ubuntu 26.04
# * This code will work for another ~35 years or so until Nextcloud hits v100,
#   so we will need another refactor for Ubuntu 60.04, 62.04 or 64.04

# Install dependencies for Nextcloud
apt_install curl php"${PHP_VER}" php"${PHP_VER}"-fpm \
	php"${PHP_VER}"-cli php"${PHP_VER}"-sqlite3 php"${PHP_VER}"-gd php"${PHP_VER}"-imap php"${PHP_VER}"-curl \
	php"${PHP_VER}"-dev php"${PHP_VER}"-gd php"${PHP_VER}"-xml php"${PHP_VER}"-mbstring php"${PHP_VER}"-zip php"${PHP_VER}"-apcu \
	php"${PHP_VER}"-intl php"${PHP_VER}"-imagick php"${PHP_VER}"-gmp php"${PHP_VER}"-bcmath

# Variable declaration
# * Not necessary, but helps keep things organized
TOTAL_NEXTCLOUD_VERSIONS=$(echo "${#nextcloud_version[*]}")
TOTAL_NEXTCLOUD_MINOR_VERSIONS=$(echo "${#nextcloud_latest_minor_version[*]}")
CURRENT_NEXTCLOUD_MAJOR_VERSION=$(echo "${nextcloud_version[-1]}")
CURRENT_NEXTCLOUD_MINOR_VERSION=$(echo "${nextcloud_latest_minor_version[-1]}")
CURRENT_NEXTCLOUD_INDEX=0
DATABASE_UPGRADES_NEEDED=0
MINOR_DB_UPGRADES_NEEDED=0
CURRENT_NEXTCLOUD_VER=""
PHP_CHECK=""
PHP_PACKAGE=""
REPAIR_CHECK=false

# If config.php exists, get version number, otherwise CURRENT_NEXTCLOUD_VER is empty.
if [ -f "$STORAGE_ROOT/owncloud/config.php" ]; then

    # Pull the current version & drop the explicit sub-version
    # (35.0.2.3 becomes 35.0.2)
	PULLED_NEXTCLOUD_VER=$(php"$PHP_VER" -r "include(\"$STORAGE_ROOT/owncloud/config.php\"); echo(\$CONFIG['version']);")
	CURRENT_NEXTCLOUD_VER="${PULLED_NEXTCLOUD_VER%.*}"

	# TESTING
	# * Manually set your version here
	# * Comment above reference, uncomment below
	# CURRENT_NEXTCLOUD_VER="35.0.2"

    # Determine how many major or minor version upgrades need to be applied to the current database
    for version in "${!nextcloud_version[@]}"; do

        # Major version check
        if [[ "${CURRENT_NEXTCLOUD_VER:0:2}" == "${nextcloud_version[$version]:0:2}" ]]; then

            DATABASE_UPGRADES_NEEDED=$(($TOTAL_NEXTCLOUD_VERSIONS - $version - 1))
            CURRENT_NEXTCLOUD_INDEX=$version

            # If already on the latest major version, how many minor upgrades are needed
            if [[ "${CURRENT_NEXTCLOUD_VER}" == ${nextcloud_version[-1]} ]]; then
                # Loop through all minor versions
                for minor_version in "${!nextcloud_latest_minor_version[@]}"; do

                    # Finds the version it currently is
                    if [[ "${CURRENT_NEXTCLOUD_VER}" == ${nextcloud_latest_minor_version[$minor_version]} ]]; then

                        # Checks if what it found, happens to also be the latest minor version
                        # If it IS, we are fully updated
                        if [[ "${CURRENT_NEXTCLOUD_VER}" == ${nextcloud_latest_minor_version[-1]} ]]; then
                            echo "----------"
                            echo "Your Nextcloud is already fully updated"
                            echo "----------"
                            echo "If you are testing, manually set your CURRENT_NEXTCLOUD_VER variable"
                            echo "Per Nextcloud, downgrading your Database is NOT supported"
                        else
                            MINOR_DB_UPGRADES_NEEDED=$(($TOTAL_NEXTCLOUD_MINOR_VERSIONS - $minor_version - 1))
                            echo "Nextcloud v${CURRENT_NEXTCLOUD_VER:0:2} requires ${MINOR_DB_UPGRADES_NEEDED} minor version upgrade(s)"
                        fi
                    fi
                done
            else
                echo "Nextcloud v${CURRENT_NEXTCLOUD_VER:0:2} requires ${DATABASE_UPGRADES_NEEDED} major version upgrade(s)"
            fi
        fi
    done
else
	CURRENT_NEXTCLOUD_VER=""
fi

# If the Nextcloud directory is missing (never been installed before, or the nextcloud version to be installed is different
# from the version currently installed, do the install/upgrade
if [ ! -d /usr/local/lib/owncloud/ ] || [[ ! ${CURRENT_NEXTCLOUD_VER} == ${CURRENT_NEXTCLOUD_MAJOR_VERSION} ]]; then

	# Stop php-fpm if running. If they are not running (which happens on a previously failed install), dont bail.
	service php"$PHP_VER"-fpm stop &> /dev/null || /bin/true

	# Backup the existing ownCloud/Nextcloud.
	# Create a backup directory to store the current installation and database to
	BACKUP_DIRECTORY=$STORAGE_ROOT/owncloud-backup/$(date +"%Y-%m-%d-%T")
	mkdir -p "$BACKUP_DIRECTORY"
	if [ -d /usr/local/lib/owncloud/ ]; then
		echo "Upgrading Nextcloud --- backing up existing installation, configuration, and database to directory to $BACKUP_DIRECTORY..."
		cp -r /usr/local/lib/owncloud "$BACKUP_DIRECTORY/owncloud-install"
	fi
	if [ -e "$STORAGE_ROOT/owncloud/owncloud.db" ]; then
		cp "$STORAGE_ROOT/owncloud/owncloud.db" "$BACKUP_DIRECTORY"
	fi
	if [ -e "$STORAGE_ROOT/owncloud/config.php" ]; then
		cp "$STORAGE_ROOT/owncloud/config.php" "$BACKUP_DIRECTORY"
	fi

    # If ownCloud or Nextcloud was previously installed....
    if [ -n "${CURRENT_NEXTCLOUD_VER}" ]; then

		if [ -e "$STORAGE_ROOT/owncloud/config.php" ]; then
			# Remove the read-onlyness of the config, which is needed for migrations, especially for v24
			sed -i -e '/config_is_read_only/d' "$STORAGE_ROOT/owncloud/config.php"

			# Remove the timezone field, as tzdata-formatted timezones are no longer supported on Ubuntu 26.04
			sed -i -e '/logtimezone/d' "$STORAGE_ROOT/owncloud/config.php"
		fi

        # Experiemental support for upgrading could be added, since our PPA still pushes updates to PHP 5.6 && PHP 7.4
        # This is such an edge case though, so probably won't be worth the effort, opting to instead, adhere to the below logic
        # and previous mentality regarding MiaB upgrades
		if [[ ${CURRENT_NEXTCLOUD_VER} =~ ^[89] ]]; then
			echo "Upgrades from Mail-in-a-Box prior to v0.28 (dated July 30, 2018) with Nextcloud < 13.0.6 (you have ownCloud 8 or 9) are not supported. Upgrade to Mail-in-a-Box version v0.30 first. Setup will continue, but skip the Nextcloud migration."
			return 0
		elif [[ ${CURRENT_NEXTCLOUD_VER} =~ ^1[012] ]]; then
			echo "Upgrades from Mail-in-a-Box prior to v0.28 (dated July 30, 2018) with Nextcloud < 13.0.6 (you have ownCloud 10, 11 or 12) are not supported. Upgrade to Mail-in-a-Box version v0.30 first. Setup will continue, but skip the Nextcloud migration."
			return 0
		elif [[ ${CURRENT_NEXTCLOUD_VER} =~ ^1[3456789] ]]; then
			echo "Upgrades from Mail-in-a-Box prior to v60 with Nextcloud 19 or earlier are not supported. Upgrade to the latest Mail-in-a-Box version supported on your machine first. Setup will continue, but skip the Nextcloud migration."
			return 0
		fi

        # Install Nextcloud major versions in a loop, until we are updated
        # Then install the latest minor version if it isn't the same
        while [ ! ${CURRENT_NEXTCLOUD_VER} == ${CURRENT_NEXTCLOUD_MAJOR_VERSION} ]; do
            # By setting the $version to CURRENT_NEXTCLOUD_INDEX=$version, we can pull every hash needed
            # for each installation, from the hash_cache.sh arrays

            # Install Major versions until we are on the latest major version
            while [ ! ${CURRENT_NEXTCLOUD_VER:0:2} == ${CURRENT_NEXTCLOUD_MAJOR_VERSION:0:2} ]; do

                # Bump the index for the next latest install, if we aren't attempting a reinstall
                if [ "$REPAIR_CHECK" = false ]; then
                    CURRENT_NEXTCLOUD_INDEX=$((CURRENT_NEXTCLOUD_INDEX + 1))
                fi

                # Clear the repair flag
                REPAIR_CHECK=false

                echo
                echo "Upgrading to Nextcloud v${nextcloud_version[$CURRENT_NEXTCLOUD_INDEX]:0:2}"
                echo

               	# Download and verify
                echo "----- downloading nextcloud core"
               	wget_verify "https://download.nextcloud.com/server/releases/nextcloud-${nextcloud_version[$CURRENT_NEXTCLOUD_INDEX]}.zip" "${nextcloud_hash_sha1[$CURRENT_NEXTCLOUD_INDEX]}" /tmp/nextcloud.zip

               	# Remove the current owncloud/Nextcloud
               	rm -rf /usr/local/lib/owncloud

               	# Extract ownCloud/Nextcloud
               	unzip -q /tmp/nextcloud.zip -d /usr/local/lib
               	mv /usr/local/lib/nextcloud /usr/local/lib/owncloud
               	rm -f /tmp/nextcloud.zip

               	# The apps we actually want are not in Nextcloud core. Download the releases from
               	# their github repositories.
               	mkdir -p /usr/local/lib/owncloud/apps

                echo "---------- downloading contacts app"
               	wget_verify "https://github.com/nextcloud-releases/contacts/releases/download/v${nextcloud_contacts_version[$CURRENT_NEXTCLOUD_INDEX]}/contacts-v${nextcloud_contacts_version[$CURRENT_NEXTCLOUD_INDEX]}.tar.gz" "${nextcloud_contacts_hash_sha1[$CURRENT_NEXTCLOUD_INDEX]}" /tmp/contacts.tgz
               	tar xf /tmp/contacts.tgz -C /usr/local/lib/owncloud/apps/
               	rm /tmp/contacts.tgz

                echo "---------- downloading calendar app"
               	wget_verify "https://github.com/nextcloud-releases/calendar/releases/download/v${nextcloud_calendar_version[$CURRENT_NEXTCLOUD_INDEX]}/calendar-v${nextcloud_calendar_version[$CURRENT_NEXTCLOUD_INDEX]}.tar.gz" "${nextcloud_calendar_hash_sha1[$CURRENT_NEXTCLOUD_INDEX]}" /tmp/calendar.tgz
               	tar xf /tmp/calendar.tgz -C /usr/local/lib/owncloud/apps/
               	rm /tmp/calendar.tgz

                echo "---------- downloading user_external app"
          		wget_verify "https://github.com/nextcloud-releases/user_external/releases/download/v${nextcloud_user_external_version[$CURRENT_NEXTCLOUD_INDEX]}/user_external-v${nextcloud_user_external_version[$CURRENT_NEXTCLOUD_INDEX]}.tar.gz" "${nextcloud_user_external_hash_sha1[$CURRENT_NEXTCLOUD_INDEX]}" /tmp/user_external.tgz
          		tar -xf /tmp/user_external.tgz -C /usr/local/lib/owncloud/apps/
          		rm /tmp/user_external.tgz

                # Fix weird permissions.
                chmod 750 /usr/local/lib/owncloud/{apps,config}

               	# Create a symlink to the config.php in STORAGE_ROOT (for upgrades we're restoring the symlink we previously
               	# put in, and in new installs we're creating a symlink and will create the actual config later).
               	ln -sf "$STORAGE_ROOT/owncloud/config.php" /usr/local/lib/owncloud/config/config.php

               	# Make sure permissions are correct or the upgrade step won't run.
               	# $STORAGE_ROOT/owncloud may not yet exist, so use -f to suppress
               	# that error.
               	chown -f -R www-data:www-data "$STORAGE_ROOT/owncloud" /usr/local/lib/owncloud || /bin/true

                # If this isn't a new installation, immediately run the upgrade script
            	if [ -e "$STORAGE_ROOT/owncloud/owncloud.db" ]; then

                    # * Nextcloud occ upgrades don't need as many php modules
                    # * After testing, below are the absolute minimum required to allow
                    #   upgrades without issues

                    echo "----- checking for compatible php modules"

                    PHP_CHECK=$(echo "php${nextcloud_php_version[$CURRENT_NEXTCLOUD_INDEX]}-cli")
                    echo "---------- expecting: $PHP_CHECK"

                    PHP_PACKAGE=$(dpkg --get-selections | awk -v pat="$PHP_CHECK" '$0~pat { print $1 }')

                    echo "---------- installed: $PHP_PACKAGE"

                    if [ ! "$PHP_PACKAGE" == php"${nextcloud_php_version[$CURRENT_NEXTCLOUD_INDEX]}"-cli ]; then

                        echo "---------- installing compatible php modules"

                        apt_install php"${nextcloud_php_version[$CURRENT_NEXTCLOUD_INDEX]}"-cli php"${nextcloud_php_version[$CURRENT_NEXTCLOUD_INDEX]}"-sqlite3 \
                                    php"${nextcloud_php_version[$CURRENT_NEXTCLOUD_INDEX]}"-apcu php"${nextcloud_php_version[$CURRENT_NEXTCLOUD_INDEX]}"-xml \
                                    php"${nextcloud_php_version[$CURRENT_NEXTCLOUD_INDEX]}"-gd php"${nextcloud_php_version[$CURRENT_NEXTCLOUD_INDEX]}"-zip \
                                    php"${nextcloud_php_version[$CURRENT_NEXTCLOUD_INDEX]}"-curl php"${nextcloud_php_version[$CURRENT_NEXTCLOUD_INDEX]}"-mbstring \
                                    php"${nextcloud_php_version[$CURRENT_NEXTCLOUD_INDEX]}"-common php"${nextcloud_php_version[$CURRENT_NEXTCLOUD_INDEX]}"-opcache \
                                    php"${nextcloud_php_version[$CURRENT_NEXTCLOUD_INDEX]}"-readline
                    else
                        echo "---------- compatible php modules already installed"
                    fi

                    echo "----- placing database in maintenance mode"
                    # Explictly place Nextcloud in Maintenance Mode
                    sudo -u www-data php"${nextcloud_php_version[$CURRENT_NEXTCLOUD_INDEX]}" --define apc.enable_cli=1 /usr/local/lib/owncloud/occ maintenance:mode --on

                    echo "----- starting database upgrade"
                    # Start the upgrade
                    sudo -u www-data php"${nextcloud_php_version[$CURRENT_NEXTCLOUD_INDEX]}" --define apc.enable_cli=1 /usr/local/lib/owncloud/occ upgrade -vvv

                    UPGRADE_CHECK=$(sudo -u www-data php"${nextcloud_php_version[$CURRENT_NEXTCLOUD_INDEX]}" --define apc.enable_cli=1 /usr/local/lib/owncloud/occ status --output=json | jq '.["needsDbUpgrade"]')
                    MAINTENANCE_CHECK=$(sudo -u www-data php"${nextcloud_php_version[$CURRENT_NEXTCLOUD_INDEX]}" --define apc.enable_cli=1 /usr/local/lib/owncloud/occ status --output=json | jq '.["maintenance"]')

                    if [ "$UPGRADE_CHECK" = false ]; then
                        echo "----- upgrade successful"

                        echo "----- updating database schema"
                  		# Update database layout to match the new version of Nextcloud
                        sudo -u www-data php"${nextcloud_php_version[$CURRENT_NEXTCLOUD_INDEX]}" --define apc.enable_cli=1 /usr/local/lib/owncloud/occ db:add-missing-columns --no-interaction -vvv
                  		sudo -u www-data php"${nextcloud_php_version[$CURRENT_NEXTCLOUD_INDEX]}" --define apc.enable_cli=1 /usr/local/lib/owncloud/occ db:add-missing-indices --no-interaction -vvv
                  		sudo -u www-data php"${nextcloud_php_version[$CURRENT_NEXTCLOUD_INDEX]}" --define apc.enable_cli=1 /usr/local/lib/owncloud/occ db:add-missing-primary-keys --no-interaction -vvv

                  		# Run conversion to BigInt identifiers,this process may take some time on large tables.
                  		sudo -u www-data php"${nextcloud_php_version[$CURRENT_NEXTCLOUD_INDEX]}" --define apc.enable_cli=1 /usr/local/lib/owncloud/occ db:convert-filecache-bigint --no-interaction -vvv

                        echo "----- exiting maintenance mode"
                        # Exit Maintenance Mode
                        sudo -u www-data php"${nextcloud_php_version[$CURRENT_NEXTCLOUD_INDEX]}" --define apc.enable_cli=1 /usr/local/lib/owncloud/occ maintenance:mode --off

                        echo "----- force-running post-upgrade background jobs"
                        # Run any additional migrations that this version of Nextcloud has scheduled, post-upgrade
                        sudo -u www-data php"${nextcloud_php_version[$CURRENT_NEXTCLOUD_INDEX]}" --define apc.enable_cli=1 -f /usr/local/lib/owncloud/cron.php

                    else
                        echo "----- upgrade failed"

                        # Check to see if we are still in Maintenance Mode
                        # Place db into Maintenance Mode for the repair
                        if [ "$MAINTENANCE_CHECK" = false ]; then
                            echo "----- re-entering maintenance mode"
                            sudo -u www-data php"${nextcloud_php_version[$CURRENT_NEXTCLOUD_INDEX]}" --define apc.enable_cli=1 /usr/local/lib/owncloud/occ maintenance:mode --on
                        fi

                        echo "----- attempting database repair"
                        # Explictly attempt to repair the database
                        sudo -u www-data php"${nextcloud_php_version[$CURRENT_NEXTCLOUD_INDEX]}" --define apc.enable_cli=1 /usr/local/lib/owncloud/occ maintenance:repair --no-interaction -vvv

                        echo "----- exiting maintenance mode"
                        # Turn off Maintenance Mode
                        sudo -u www-data php"${nextcloud_php_version[$CURRENT_NEXTCLOUD_INDEX]}" --define apc.enable_cli=1 /usr/local/lib/owncloud/occ maintenance:mode --off

                        echo "----- restarting upgrade"
                        # We will attempt a reinstall
                        REPAIR_CHECK=true
                    fi
            	fi

                CURRENT_NEXTCLOUD_VER=$(php"$PHP_VER" -r "include(\"$STORAGE_ROOT/owncloud/config.php\"); echo(\$CONFIG['version']);")
            done

            # Install latest minor version
            # We keep all versions from the latest release
            # Target the latest minor using the -1 syntax on the array lookup
            # For apps, target using -1, since those are compatible with the current major version
            echo
            echo "Installing Nextcloud v${nextcloud_latest_minor_version[-1]}"
            echo

           	# Download and verify
            echo "----- downloading nextcloud core"
           	wget_verify "https://download.nextcloud.com/server/releases/nextcloud-${nextcloud_latest_minor_version[-1]}.zip" "${nextcloud_latest_minor_hash_sha1[-1]}" /tmp/nextcloud.zip

           	# Remove the current owncloud/Nextcloud
           	rm -rf /usr/local/lib/owncloud

           	# Extract ownCloud/Nextcloud
           	unzip -q /tmp/nextcloud.zip -d /usr/local/lib
           	mv /usr/local/lib/nextcloud /usr/local/lib/owncloud
           	rm -f /tmp/nextcloud.zip

           	# The apps we actually want are not in Nextcloud core. Download the releases from
           	# their github repositories.
           	mkdir -p /usr/local/lib/owncloud/apps

            echo "---------- downloading contacts app"
           	wget_verify "https://github.com/nextcloud-releases/contacts/releases/download/v${nextcloud_contacts_version[-1]}/contacts-v${nextcloud_contacts_version[-1]}.tar.gz" "${nextcloud_contacts_hash_sha1[-1]}" /tmp/contacts.tgz
           	tar xf /tmp/contacts.tgz -C /usr/local/lib/owncloud/apps/
           	rm /tmp/contacts.tgz

            echo "---------- downloading calendar app"
           	wget_verify "https://github.com/nextcloud-releases/calendar/releases/download/v${nextcloud_calendar_version[-1]}/calendar-v${nextcloud_calendar_version[-1]}.tar.gz" "${nextcloud_calendar_hash_sha1[-1]}" /tmp/calendar.tgz
           	tar xf /tmp/calendar.tgz -C /usr/local/lib/owncloud/apps/
           	rm /tmp/calendar.tgz

            echo "---------- downloading user_external app"
            wget_verify "https://github.com/nextcloud-releases/user_external/releases/download/v${nextcloud_user_external_version[-1]}/user_external-v${nextcloud_user_external_version[-1]}.tar.gz" "${nextcloud_user_external_hash_sha1[-1]}" /tmp/user_external.tgz
            tar -xf /tmp/user_external.tgz -C /usr/local/lib/owncloud/apps/
            rm /tmp/user_external.tgz

            # Fix weird permissions.
            chmod 750 /usr/local/lib/owncloud/{apps,config}

           	# Create a symlink to the config.php in STORAGE_ROOT (for upgrades we're restoring the symlink we previously
           	# put in, and in new installs we're creating a symlink and will create the actual config later).
           	ln -sf "$STORAGE_ROOT/owncloud/config.php" /usr/local/lib/owncloud/config/config.php

           	# Make sure permissions are correct or the upgrade step won't run.
           	# $STORAGE_ROOT/owncloud may not yet exist, so use -f to suppress
           	# that error.
           	chown -f -R www-data:www-data "$STORAGE_ROOT/owncloud" /usr/local/lib/owncloud || /bin/true

            CURRENT_NEXTCLOUD_VER="$CURRENT_NEXTCLOUD_MAJOR_VERSION"
        done
    else

        echo
        echo "Installing Nextcloud v${nextcloud_version[-1]}"
        echo

       	# Download and verify
        echo "----- downloading nextcloud core"
       	wget_verify "https://download.nextcloud.com/server/releases/nextcloud-${nextcloud_version[-1]}.zip" "${nextcloud_hash_sha1[-1]}" /tmp/nextcloud.zip

       	# Remove the current owncloud/Nextcloud
       	rm -rf /usr/local/lib/owncloud

       	# Extract ownCloud/Nextcloud
       	unzip -q /tmp/nextcloud.zip -d /usr/local/lib
       	mv /usr/local/lib/nextcloud /usr/local/lib/owncloud
       	rm -f /tmp/nextcloud.zip

       	# The apps we actually want are not in Nextcloud core. Download the releases from
       	# their github repositories.
       	mkdir -p /usr/local/lib/owncloud/apps

        echo "---------- downloading contacts app"
       	wget_verify "https://github.com/nextcloud-releases/contacts/releases/download/v${nextcloud_contacts_version[-1]}/contacts-v${nextcloud_contacts_version[-1]}.tar.gz" "${nextcloud_contacts_hash_sha1[-1]}" /tmp/contacts.tgz
       	tar xf /tmp/contacts.tgz -C /usr/local/lib/owncloud/apps/
       	rm /tmp/contacts.tgz

        echo "---------- downloading calendar app"
       	wget_verify "https://github.com/nextcloud-releases/calendar/releases/download/v${nextcloud_calendar_version[-1]}/calendar-v${nextcloud_calendar_version[-1]}.tar.gz" "${nextcloud_calendar_hash_sha1[-1]}" /tmp/calendar.tgz
       	tar xf /tmp/calendar.tgz -C /usr/local/lib/owncloud/apps/
       	rm /tmp/calendar.tgz

        echo "---------- downloading user_external app"
        wget_verify "https://github.com/nextcloud-releases/user_external/releases/download/v${nextcloud_user_external_version[-1]}/user_external-v${nextcloud_user_external_version[-1]}.tar.gz" "${nextcloud_user_external_hash_sha1[-1]}" /tmp/user_external.tgz
        tar -xf /tmp/user_external.tgz -C /usr/local/lib/owncloud/apps/
        rm /tmp/user_external.tgz

        # Fix weird permissions.
        chmod 750 /usr/local/lib/owncloud/{apps,config}

       	# Create a symlink to the config.php in STORAGE_ROOT (for upgrades we're restoring the symlink we previously
       	# put in, and in new installs we're creating a symlink and will create the actual config later).
       	ln -sf "$STORAGE_ROOT/owncloud/config.php" /usr/local/lib/owncloud/config/config.php

       	# Make sure permissions are correct or the upgrade step won't run.
       	# $STORAGE_ROOT/owncloud may not yet exist, so use -f to suppress
       	# that error.
       	chown -f -R www-data:www-data "$STORAGE_ROOT/owncloud" /usr/local/lib/owncloud || /bin/true

    fi
fi

# ### Configuring Nextcloud

echo
echo "Configuring Nextcloud"
echo


# ----- START PATCH -----
# ONLY FOR NEXTCLOUD 35
# If you are here, you should be on the latest version of Nextcloud
####
# temporary patch for user_external app
# manually bump info.xml to 35, allowing user_external to be used in Nextcloud 35
# Remove when https://github.com/nextcloud/user_external is bumped for Nextcloud 35
####

echo "----- implementing temporary patch"

apt_install xmlstarlet

xmlstarlet ed -L -u 'info/dependencies/nextcloud[@min-version="31"]/@max-version' -v '35' /usr/local/lib/owncloud/apps/user_external/appinfo/info.xml

# ----- END PATCH -----
####


# Setup Nextcloud if the Nextcloud database does not yet exist. Running setup when
# the database does exist wipes the database and user data.
if [ ! -f "$STORAGE_ROOT/owncloud/owncloud.db" ]; then

    echo "----- updating new installation"

	# Create user data directory
	mkdir -p "$STORAGE_ROOT/owncloud"

	# Create an initial configuration file.
	instanceid=oc$(echo "$PRIMARY_HOSTNAME" | sha1sum | fold -w 10 | head -n 1)
	cat > "$STORAGE_ROOT/owncloud/config.php" <<EOF;
<?php
\$CONFIG = array (
  'datadirectory' => '$STORAGE_ROOT/owncloud',

  'instanceid' => '$instanceid',

  'forcessl' => true, # if unset/false, Nextcloud sends a HSTS=0 header, which conflicts with nginx config

  'overwritewebroot' => '/cloud',
  'overwrite.cli.url' => '/cloud',
  'user_backends' => array(
    array(
      'class' => '\OCA\UserExternal\IMAP',
      'arguments' => array(
        '127.0.0.1', 143, null, null, false, false
       ),
    ),
  ),
  'memcache.local' => '\OC\Memcache\APCu',
);
?>
EOF

	# Create an auto-configuration file to fill in database settings
	# when the install script is run. Make an administrator account
	# here or else the install can't finish.
	adminpassword=$(dd if=/dev/urandom bs=1 count=40 2>/dev/null | sha1sum | fold -w 30 | head -n 1)
	cat > /usr/local/lib/owncloud/config/autoconfig.php <<EOF;
<?php
\$AUTOCONFIG = array (
  # storage/database
  'directory' => '$STORAGE_ROOT/owncloud',
  'dbtype' => 'sqlite3',

  # create an administrator account with a random password so that
  # the user does not have to enter anything on first load of Nextcloud
  'adminlogin'    => 'root',
  'adminpass'     => '$adminpassword',
);
?>
EOF

	# Set permissions
	chown -R www-data:www-data "$STORAGE_ROOT/owncloud" /usr/local/lib/owncloud

	# Execute Nextcloud's setup step, which creates the Nextcloud sqlite database.
	# It also wipes it if it exists. And it updates config.php with database
	# settings and deletes the autoconfig.php file.
	(cd /usr/local/lib/owncloud || exit; sudo -u www-data php"$PHP_VER" /usr/local/lib/owncloud/index.php;)
fi

echo "----- updating configuration"

# Update config.php.
# * trusted_domains is reset to localhost by autoconfig starting with ownCloud 8.1.1,
#   so set it here. It also can change if the box's PRIMARY_HOSTNAME changes, so
#   this will make sure it has the right value.
# * Some settings weren't included in previous versions of Mail-in-a-Box.
# * We need to set the timezone to the system timezone to allow fail2ban to ban
#   users within the proper timeframe
# * We need to set the logdateformat to something that will work correctly with fail2ban
# * mail_domain' needs to be set every time we run the setup. Making sure we are setting
#   the correct domain name if the domain is being change from the previous setup.
# Use PHP to read the settings file, modify it, and write out the new settings array.
TIMEZONE=$(timedatectl show -p Timezone --value)
CONFIG_TEMP=$(/bin/mktemp)
php"$PHP_VER" <<EOF > "$CONFIG_TEMP" && mv "$CONFIG_TEMP" "$STORAGE_ROOT/owncloud/config.php";
<?php
include("$STORAGE_ROOT/owncloud/config.php");

\$CONFIG['config_is_read_only'] = false;
\$CONFIG['appstoreenabled'] = false; # https://discourse.mailinabox.email/t/problems-with-z-push-and-nextcloud-likely-after-package-updates-today/16460/21

\$CONFIG['trusted_domains'] = array('$PRIMARY_HOSTNAME');

\$CONFIG['memcache.local'] = '\OC\Memcache\APCu';
\$CONFIG['overwrite.cli.url'] = 'https://${PRIMARY_HOSTNAME}/cloud';

\$CONFIG['logtimezone'] = '$TIMEZONE';
\$CONFIG['logdateformat'] = 'Y-m-d H:i:s';

\$CONFIG['user_backends'] = array(
  array(
    'class' => '\OCA\UserExternal\IMAP',
    'arguments' => array(
      '127.0.0.1', 143, null, null, false, false
    ),
  ),
);

\$CONFIG['mail_domain'] = '$PRIMARY_HOSTNAME';
\$CONFIG['mail_from_address'] = 'administrator'; # just the local part, matches the required administrator alias on mail_domain/$PRIMARY_HOSTNAME
\$CONFIG['mail_smtpmode'] = 'sendmail';
\$CONFIG['mail_smtpauth'] = true; # if smtpmode is smtp
\$CONFIG['mail_smtphost'] = '127.0.0.1'; # if smtpmode is smtp
\$CONFIG['mail_smtpport'] = '587'; # if smtpmode is smtp
\$CONFIG['mail_smtpsecure'] = ''; # if smtpmode is smtp, must be empty string
\$CONFIG['mail_smtpname'] = ''; # if smtpmode is smtp, set this to a mail user
\$CONFIG['mail_smtppassword'] = ''; # if smtpmode is smtp, set this to the user's password

echo "<?php\n\\\$CONFIG = ";
var_export(\$CONFIG);
echo ";";
?>
EOF
chown www-data:www-data "$STORAGE_ROOT/owncloud/config.php"

echo "----- disabling firstrunwizard app"

# Enable/disable apps. Note that this must be done after the Nextcloud setup.
# The firstrunwizard gave Josh all sorts of problems, so disabling that.
# user_external is what allows Nextcloud to use IMAP for login. The contacts
# and calendar apps are the extensions we really care about here.
hide_output sudo -u www-data php"$PHP_VER" /usr/local/lib/owncloud/console.php app:disable firstrunwizard

echo "----- enabling user_external app"
hide_output sudo -u www-data php"$PHP_VER" /usr/local/lib/owncloud/console.php app:enable user_external
echo "----- enabling contacts app"
hide_output sudo -u www-data php"$PHP_VER" /usr/local/lib/owncloud/console.php app:enable contacts
echo "----- enabling calendar app"
hide_output sudo -u www-data php"$PHP_VER" /usr/local/lib/owncloud/console.php app:enable calendar

echo "----- re-running database upgrade with enabled apps"

# Start the upgrade
sudo -u www-data php"$PHP_VER" --define apc.enable_cli=1 /usr/local/lib/owncloud/occ upgrade -vvv

UPGRADE_CHECK=$(sudo -u www-data php"$PHP_VER" --define apc.enable_cli=1 /usr/local/lib/owncloud/occ status --output=json | jq '.["needsDbUpgrade"]')
MAINTENANCE_CHECK=$(sudo -u www-data php"$PHP_VER" --define apc.enable_cli=1 /usr/local/lib/owncloud/occ status --output=json | jq '.["maintenance"]')

if [ "$UPGRADE_CHECK" = false ]; then
    echo "----- upgrade successful"

    echo "----- updating database schema"
    # Update database layout to match the new version of Nextcloud
    sudo -u www-data php"$PHP_VER" --define apc.enable_cli=1 /usr/local/lib/owncloud/occ db:add-missing-columns --no-interaction -vvv
    sudo -u www-data php"$PHP_VER" --define apc.enable_cli=1 /usr/local/lib/owncloud/occ db:add-missing-indices --no-interaction -vvv
    sudo -u www-data php"$PHP_VER" --define apc.enable_cli=1 /usr/local/lib/owncloud/occ db:add-missing-primary-keys --no-interaction -vvv

    # Run conversion to BigInt identifiers,this process may take some time on large tables.
    sudo -u www-data php"$PHP_VER" --define apc.enable_cli=1 /usr/local/lib/owncloud/occ db:convert-filecache-bigint --no-interaction -vvv

    echo "----- exiting maintenance mode"
    # Exit Maintenance Mode
    sudo -u www-data php"$PHP_VER" --define apc.enable_cli=1 /usr/local/lib/owncloud/occ maintenance:mode --off

    echo "----- force-running post-upgrade background jobs"
    # Run any additional migrations that this version of Nextcloud has scheduled, post-upgrade
    sudo -u www-data php"$PHP_VER" --define apc.enable_cli=1 -f /usr/local/lib/owncloud/cron.php

else
    echo "----- upgrade failed"

    # Check to see if we are still in Maintenance Mode
    # Place db into Maintenance Mode for the repair
    if [ "$MAINTENANCE_CHECK" = false ]; then
        echo "----- re-entering maintenance mode"
        sudo -u www-data php"$PHP_VER" --define apc.enable_cli=1 /usr/local/lib/owncloud/occ maintenance:mode --on
    fi

    echo "----- attempting database repair"
    # Explictly attempt to repair the database
    sudo -u www-data php"$PHP_VER" --define apc.enable_cli=1 /usr/local/lib/owncloud/occ maintenance:repair --no-interaction -vvv

    echo "----- exiting maintenance mode"
    # Turn off Maintenance Mode
    sudo -u www-data php"$PHP_VER" --define apc.enable_cli=1 /usr/local/lib/owncloud/occ maintenance:mode --off

fi

# Disable default apps that we don't support
sudo -u www-data \
	php"$PHP_VER" --define apc.enable_cli=1 /usr/local/lib/owncloud/occ app:disable photos dashboard activity office circles \
	| (grep -v "No such app enabled" || /bin/true)

echo "----- disabled unsupported apps"

# Set PHP FPM values to support large file uploads
# (semicolon is the comment character in this file, hashes produce deprecation warnings)

echo "----- customizing installation based on recommended settings"

tools/editconf.py /etc/php/"$PHP_VER"/fpm/php.ini -c ';' \
	upload_max_filesize=16G \
	post_max_size=16G \
	output_buffering=16384 \
	memory_limit=512M \
	max_execution_time=600 \
	short_open_tag=On

# Set Nextcloud recommended opcache settings
tools/editconf.py /etc/php/"$PHP_VER"/cli/php.ini -c ';' \
	opcache.enable=1 \
	opcache.enable_cli=1 \
	opcache.interned_strings_buffer=8 \
	opcache.max_accelerated_files=10000 \
	opcache.memory_consumption=128 \
	opcache.save_comments=1 \
	opcache.revalidate_freq=1

# Migrate users_external data from <0.6.0 to version 3.0.0
# (see https://github.com/nextcloud/user_external).
# This version was probably in use in Mail-in-a-Box v0.41 (February 26, 2019) and earlier.
# We moved to v0.6.3 in 193763f8. Ignore errors - maybe there are duplicated users with the
# correct backend already

echo "----- migrating user_external data -- ignore errors"
sqlite3 "$STORAGE_ROOT/owncloud/owncloud.db" "UPDATE oc_users_external SET backend='127.0.0.1';" || /bin/true

# Set up a general cron job for Nextcloud.
# Also add another job for Calendar updates, per advice in the Nextcloud docs
# https://docs.nextcloud.com/server/24/admin_manual/groupware/calendar.html#background-jobs

echo "----- customizing background jobs"

cat > /etc/cron.d/mailinabox-nextcloud << EOF;
#!/bin/bash
# Mail-in-a-Box
*/5 * * * *	www-data	php$PHP_VER -f /usr/local/lib/owncloud/cron.php
*/5 * * * *	www-data	php$PHP_VER -f /usr/local/lib/owncloud/occ dav:send-event-reminders
EOF
chmod +x /etc/cron.d/mailinabox-nextcloud

# We also need to change the sending mode from background-job to occ.
# Or else the reminders will just be sent as soon as possible when the background jobs run.
hide_output sudo -u www-data php"$PHP_VER" -f /usr/local/lib/owncloud/occ config:app:set dav sendEventRemindersMode --value occ

# Now set the config to read-only.
# Do this only at the very bottom when no further occ commands are needed.
sed -i'' "s/'config_is_read_only'\s*=>\s*false/'config_is_read_only' => true/" "$STORAGE_ROOT/owncloud/config.php"

# Rotate the nextcloud.log file

echo "----- rotating logs files"

cat > /etc/logrotate.d/nextcloud <<EOF
# Nextcloud logs
$STORAGE_ROOT/owncloud/nextcloud.log {
		size 10M
		create 640 www-data www-data
		rotate 30
		copytruncate
		missingok
		compress
}
EOF

# There's nothing much of interest that a user could do as an admin for Nextcloud,
# and there's a lot they could mess up, so we don't make any users admins of Nextcloud.
# But if we wanted to, we would do this:
# ```
# for user in $(management/cli.py user admins); do
#	 sqlite3 $STORAGE_ROOT/owncloud/owncloud.db "INSERT OR IGNORE INTO oc_group_user VALUES ('admin', '$user')"
# done
# ```

echo "---------- NEXTCLOUD UPGRADE COMPLETE ----------"
echo
echo "cleaning unused php modules"

# Search and remove unused php modules
for version in "${!nextcloud_php_version[@]}"; do

    # Check to make sure the php version is not the version we are actively using
    if [[ ! "${nextcloud_php_version[$version]}" == "$PHP_VER" ]]; then

        PHP_CHECK=$(echo "php${nextcloud_php_version[$version]}-cli")
        PHP_PACKAGE=$(dpkg --get-selections | awk -v pat="$PHP_CHECK" '$0~pat { print $1 }')

        # is it installed
        if [ "$PHP_PACKAGE" == "$PHP_CHECK" ]; then
            hide_output apt-get purge -y php"${nextcloud_php_version[$version]}"-cli php"${nextcloud_php_version[$version]}"-sqlite3 \
                        php"${nextcloud_php_version[$version]}"-apcu php"${nextcloud_php_version[$version]}"-xml \
                        php"${nextcloud_php_version[$version]}"-gd php"${nextcloud_php_version[$version]}"-zip \
                        php"${nextcloud_php_version[$version]}"-curl php"${nextcloud_php_version[$version]}"-mbstring \
                        php"${nextcloud_php_version[$version]}"-common php"${nextcloud_php_version[$version]}"-opcache \
                        php"${nextcloud_php_version[$version]}"-readline

            # We want to explicitly inform the user that this runs, so we are enabling verbose mode
            rm -rf /etc/php/"${nextcloud_php_version[$version]}" -v
        fi

    fi
done

# Enable PHP modules and restart PHP.
restart_service php"$PHP_VER"-fpm
