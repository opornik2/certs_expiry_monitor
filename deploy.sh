#!/bin/bash

FULLNAME='Certificates Expiry Monitor'
SHORTNAME='certs_exp_monitor'
VERSION='1.4'
GIT_URL='https://apps.intra.net/bitbucket/project/app.git'
GIT_BRANCH='certificates_automation'
GIT_DIRECTORY='certs_expiry_monitor'
SCRIPT_PATH='/home/ubuntu/certificates/expiry_monitor'
SYSTEMD_SERVICE_PATH='/lib/systemd/system'
RED='\033[0;31m'
GREEN='\033[0;32m'
CYAN='\033[0;36m'
NC='\033[0m'
FRONTENDNODE=$(grep frontend1 /home/ubuntu/myhosts.txt | sed -r 's/\s+/ /g' | cut -f1 -d' ' | tr A-Z a-z)

timestamp() { echo "[$(date '+%d-%m-%y %H:%M:%S')]" ; }
log_info() { printf "$CYAN [$2]$(timestamp) $1 $NC\n" ; }
log_warn() { printf "$YELLOW [$2]$(timestamp) $1 $NC\n" ; }
log_err() { printf "$RED [$2]$(timestamp) $1 $NC\n" ; }
log_ok() { printf "$GREEN [$2]$(timestamp) $1 $NC\n" ; }
log_usage() { printf "$CYAN $1 $NC\n" ; }


function usage() {
    log_usage "$FULLNAME for App deploy/backout script"
    log_usage "version $VERSION"
    log_usage "usage: "
    log_usage "  $0 <clone> - clone required files from GIT"
    log_usage "  $0 <deploy> - deploy"
    log_usage "  $0 <backout> - backout"
}


function clone_repo() {
    log_info "Clonning files from GIT repo..."

    export https_proxy=''
    git clone $GIT_URL -b $GIT_BRANCH --depth 1 $GIT_DIRECTORY  -q
    cd certs_expiry_monitor
    git filter-branch --prune-empty --subdirectory-filter certs_expiry_monitor HEAD > /dev/null
    cd ..
    rm -rf  $SCRIPT_PATH
    mv $GIT_DIRECTORY $SCRIPT_PATH
    log_info "Now run:\ncd $SCRIPT_PATH; bash $0 deploy"
}


function deploy() {
    scp -q unpack_credential.py ubuntu@$FRONTENDNODE:/opt/app/common/src/python/
    [[ $? == 0 ]] && log_ok "Python script copied to frontend1..." || log_err "Python script not copied to frontend1!"

    mkdir -p $SCRIPT_PATH && mkdir -p $SCRIPT_PATH/systemd
    [[ $? == 0 ]] && log_ok "Destination directory created..." || log_err "Destination directory not created!"

    chmod +x $SHORTNAME.sh
    cp unpack_credential.py $SCRIPT_PATH/
    cp $SHORTNAME.sh $SCRIPT_PATH/ && cp systemd/* $SCRIPT_PATH/systemd/
    [[ $? == 0 ]] && log_ok "Files copied to destination directory..." || log_err "Files not copied to destination directory!"

    chmod 644 $SCRIPT_PATH/systemd/*.{service,timer}
    sudo cp $SCRIPT_PATH/systemd/*.{service,timer} $SYSTEMD_SERVICE_PATH/
    [[ $? == 0 ]] && log_ok "systemd files copied to $SYSTEMD_SERVICE_PATH" || log_err "systemd files not copied to $SYSTEMD_SERVICE_PATH !"

    sudo systemctl enable $SHORTNAME.timer
    [[ $? == 0 ]] && log_ok "$SHORTNAME systemd timer enabled" || log_err "$SHORTNAME systemd timer not enabled!"
    sudo systemctl restart $SHORTNAME.timer
    [[ $? == 0 ]] && log_ok "$SHORTNAME systemd timer (re)started" || log_err "$SHORTNAME systemd timer not (re)started!"

    sudo systemctl enable $SHORTNAME.service
    [[ $? == 0 ]] && log_ok "$SHORTNAME systemd service enabled" || log_err "$SHORTNAME systemd service not enabled!"

    sudo systemctl daemon-reload
    [[ $? == 0 ]] && log_ok "systemctl daemon reloaded to apply timers" || log_err "systemctl daemon not reloaded!"

    log_info "If everything is green and OK you can remove this deployment directory and all files inside."
}

function backout() {
    log_info "Running backout..."

    ssh -q ubuntu@$FRONTENDNODE "rm -f /opt/app/common/src/python/unpack_credential.py"
    [[ $? == 0 ]] && log_ok "Python script removed from frontend1..." || log_err "Python script not removed from frontend1!"

    sudo systemctl stop $SHORTNAME.timer
    [[ $? == 0 ]] && log_ok "$SHORTNAME systemd timer stopped"
    sudo systemctl disable $SHORTNAME.timer
    [[ $? == 0 ]] && log_ok "$SHORTNAME systemd timer disabled"

    sudo systemctl stop $SHORTNAME.service
    [[ $? == 0 ]] && log_ok "$SHORTNAME systemd service stopped"
    sudo systemctl disable $SHORTNAME.service
    [[ $? == 0 ]] && log_ok "$SHORTNAME systemd service disabled"

    sudo systemctl daemon-reload
    [[ $? == 0 ]] && log_ok "systemctl daemon reloaded to clear timers"

    sudo rm $SYSTEMD_SERVICE_PATH/$SHORTNAME.{service,timer}
    [[ $? == 0 ]] && log_ok "systemd files removed from $SYSTEMD_SERVICE_PATH"

    rm -rf $SCRIPT_PATH
    [[ $? == 0 ]] && log_ok "Destination directory removed"
}


if [ $# -eq 0 ]; then
    usage
    exit 1
else
    if [ "$1" == 'deploy' ]; then
        log_info "Starting $0 version $VERSION in $1 mode"
        deploy
    elif [ "$1" == 'backout' ]; then
        log_info "Starting $0 version $VERSION in $1 mode"
        backout
    elif [ "$1" == 'clone' ]; then
        log_info "Starting $0 version $VERSION in $1 mode"
        clone_repo
    else
        usage
    fi
    exit 0
fi

