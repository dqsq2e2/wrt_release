#!/usr/bin/env bash

set -e
set -o errexit
set -o errtrace

error_handler() {
    echo "Error occurred in script at line: ${BASH_LINENO[0]}, command: '${BASH_COMMAND}'"
}

trap 'error_handler' ERR

REPO_URL=$1
REPO_BRANCH=$2
BUILD_DIR=$3
COMMIT_HASH=$4

# 转换为绝对路径，避免后续 cd 后路径失效。
if [[ "$BUILD_DIR" != /* ]]; then
    BUILD_DIR="$(pwd)/$BUILD_DIR"
fi

FEEDS_CONF="feeds.conf.default"
GOLANG_REPO="https://github.com/sbwml/packages_lang_golang"
GOLANG_BRANCH="27.x"
LUCI_STACK=${LUCI_STACK:-none}
case "$LUCI_STACK" in
    none)
        THEME_SET=bootstrap
        ;;
    istore)
        THEME_SET=argon
        ;;
    vantage)
        THEME_SET=vantage
        ;;
    *)
        echo "Error: invalid LUCI_STACK: $LUCI_STACK" >&2
        exit 1
        ;;
esac
LAN_ADDR=${LAN_ADDR:-192.168.1.1}
LUCKY_VARIANT=${LUCKY_VARIANT:-wanji_docker}
SLIM_OPENCLASH=${SLIM_OPENCLASH:-0}
DOCKER_STACK_PATCHES_ENABLED=${DOCKER_STACK_PATCHES_ENABLED:-0}
DAED_PACKAGES_ENABLED=${DAED_PACKAGES_ENABLED:-0}
HONK_PACKAGES_ENABLED=${HONK_PACKAGES_ENABLED:-0}

case "$LUCKY_VARIANT" in
    lucky|wanji|wanji_docker|xiaojv|xiaojv_waf) ;;
    *)
        echo "Error: LUCKY_VARIANT must be lucky, wanji, wanji_docker, xiaojv or xiaojv_waf, got: $LUCKY_VARIANT" >&2
        exit 1
        ;;
esac

case "$SLIM_OPENCLASH" in
    0|1) ;;
    *)
        echo "Error: SLIM_OPENCLASH must be 0 or 1, got: $SLIM_OPENCLASH" >&2
        exit 1
        ;;
esac

case "$DOCKER_STACK_PATCHES_ENABLED" in
    0|1) ;;
    *)
        echo "Error: DOCKER_STACK_PATCHES_ENABLED must be 0 or 1, got: $DOCKER_STACK_PATCHES_ENABLED" >&2
        exit 1
        ;;
esac

case "$DAED_PACKAGES_ENABLED" in
    0|1) ;;
    *)
        echo "Error: DAED_PACKAGES_ENABLED must be 0 or 1, got: $DAED_PACKAGES_ENABLED" >&2
        exit 1
        ;;
esac

case "$HONK_PACKAGES_ENABLED" in
    0|1) ;;
    *)
        echo "Error: HONK_PACKAGES_ENABLED must be 0 or 1, got: $HONK_PACKAGES_ENABLED" >&2
        exit 1
        ;;
esac

SCRIPT_DIR=$(cd $(dirname $0) && pwd)
BASE_PATH=${BASE_PATH:-$SCRIPT_DIR}

# 按静态职责加载模块，执行顺序仍由本脚本统一控制。
source "$SCRIPT_DIR/modules/network.sh"
source "$SCRIPT_DIR/modules/repo.sh"
source "$SCRIPT_DIR/modules/feeds.sh"
source "$SCRIPT_DIR/modules/custom_feed.sh"
source "$SCRIPT_DIR/modules/verify.sh"
source "$SCRIPT_DIR/modules/docker.sh"
source "$SCRIPT_DIR/modules/cups.sh"
source "$SCRIPT_DIR/modules/feed_source_fixes.sh"
source "$SCRIPT_DIR/modules/package_source_updates.sh"
source "$SCRIPT_DIR/modules/target_fixes.sh"
source "$SCRIPT_DIR/modules/luci_fixes.sh"
source "$SCRIPT_DIR/modules/luci_stacks.sh"
source "$SCRIPT_DIR/modules/service_fixes.sh"

docker_stack_patches_enabled() {
    [[ "$DOCKER_STACK_PATCHES_ENABLED" == "1" ]]
}


# 阶段顺序不可随意调整：feeds install 前后依赖的目录不同。
stage_repo_checkout() {
    # 从干净的上游源码树开始，保证后续修正基线一致。
    clone_repo
    clean_up
    reset_feeds_conf
}

stage_upstream_feeds_update() {
    # 先生成上游 feeds/* 工作树。
    update_feeds
}

stage_feed_source_cleanup() {
    # 清理会与 custom_feed 替换包冲突的上游 feed 包。
    remove_unwanted_packages
    remove_tweaked_packages
}

stage_custom_feed_prepare() {
    # custom_feed 以 src-link 加入 feeds，仍属于 install 前阶段。
    install_custom_feed
}

stage_pre_install_source_fixes() {
    # 这里仅修改源码树与 feeds/*，不能依赖 package/feeds/*。
    update_homeproxy
    fix_default_set
    update_golang
    restrict_x64_node_host_binary
    change_dnsmasq2full
    fix_mk_def_depends

    update_default_lan_addr
    remove_something_nss_kmod
    update_affinity_script
    update_ath11k_fw
    # fix_mkpkg_format_invalid
    change_cpuusage
    update_tcping
    add_ax6600_led
    set_custom_task
    apply_passwall_tweaks
    update_nss_pbuf_performance
    set_build_signature
    update_nss_diag
    update_menu_location
    fix_compile_coremark
    update_dnsmasq_conf
    add_backup_info_to_sysupgrade
    update_mosdns_deconfig
    case "$LUCI_STACK" in
        istore)
            fix_quickstart
            fix_quickstart_assets "$(get_custom_feed_worktree_dir)/luci-app-quickstart"
            ;;
        vantage)
            prepare_vantage_stack
            ;;
    esac
    update_oaf_deconfig
    add_timecontrol
    add_quickfile
    update_lucky
    if [[ $SLIM_OPENCLASH == 1 ]]; then
        trim_openclash_geosite
        trim_openclash_zashboard
    fi
    update_smartdns
    update_mwan3_fw4
    if docker_stack_patches_enabled; then
        update_dockerman
    else
        echo "Skipping Dockerman source update: effective fragments do not include docker_deps."
    fi
    set_nginx_default_config
    update_uwsgi_limit_as
    update_nginx_ubus_module
    verify_native_apk_repository_support
    fix_easytier_mk
    fix_luci_dispatcher_ubus_fork
    remove_attendedsysupgrade
    fix_kconfig_recursive_dependency
}

stage_feeds_install() {
    # install 后才会生成 package/feeds/*。
    install_feeds
}

stage_post_install_package_fixes() {
    # 这里处理已安装到 package/feeds/* 的包和最终一致性检查。
    verify_custom_feed_installed_paths
    if docker_stack_patches_enabled; then
        docker_stack_sync_nftables_compat "$BUILD_DIR" "0"
    else
        echo "Skipping Docker nftables compatibility patches: effective fragments do not include docker_deps."
    fi
    fix_cups_libcups_avahi_depends
    fix_easytier_lua
    update_adguardhome
    update_script_priority
    update_geoip
    fix_openssl_ktls
    fix_netfilter_kmod_clash
    fix_quectel_cm
    install_pbr_cmcc
    fix_pbr_ip_forward
    apply_custom_feed_patches
    # apply_hash_fixes
}

main() {
    stage_repo_checkout
    stage_upstream_feeds_update
    stage_feed_source_cleanup
    stage_custom_feed_prepare
    stage_pre_install_source_fixes
    stage_feeds_install
    stage_post_install_package_fixes
}

main "$@"
