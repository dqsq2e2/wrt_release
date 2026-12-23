#!/usr/bin/env bash
# install_feeds 前的 feed 工作树修正。

remove_unwanted_packages() {
    # 移除将由 custom_feed 接管或会产生冲突的上游包。
    local luci_packages=(
        "luci-app-passwall" "luci-app-ddns-go" "luci-app-rclone" "luci-app-ssr-plus"
        "luci-app-vssr" "luci-app-daed" "luci-app-dae" "luci-app-alist" "luci-app-homeproxy"
        "luci-app-haproxy-tcp" "luci-app-openclash" "luci-app-mihomo" "luci-app-appfilter"
        "luci-app-msd_lite" "luci-app-unblockneteasemusic" "luci-app-adguardhome"
        "luci-app-store"
    )
    local packages_net=(
        "haproxy" "xray-core" "xray-plugin" "dns2socks" "alist" "hysteria"
        "mosdns" "adguardhome" "ddns-go" "naiveproxy" "shadowsocks-rust"
        "sing-box" "v2ray-core" "v2ray-geodata" "v2ray-plugin" "tuic-client"
        "chinadns-ng" "ipt2socks" "tcping" "trojan-plus" "simple-obfs" "shadowsocksr-libev"
        "dae" "daed" "mihomo" "geoview" "open-app-filter" "msd_lite"
    )
    local packages_utils=(
        "cups"
    )
    if supports_ucode_luci_themes && [[ ${LUCI_STACK:-none} != none ]]; then
        luci_packages+=(luci-app-aurora-config luci-theme-aurora)
        if [[ $LUCI_STACK == istore ]]; then
            luci_packages+=(luci-app-argon-config luci-theme-argon)
        else
            luci_packages+=(luci-app-vantage luci-theme-vantage)
        fi
    fi
    if [[ ${DAED_PACKAGES_ENABLED:-0} == "1" ]]; then
        luci_packages+=("luci-app-daede")
    fi
    if [[ ${HONK_PACKAGES_ENABLED:-0} == "1" ]]; then
        luci_packages+=("luci-app-honk")
        packages_net+=("honk")
    fi
    for pkg in "${luci_packages[@]}"; do
        if [[ -d ./feeds/luci/applications/$pkg ]]; then
            \rm -rf ./feeds/luci/applications/$pkg
        fi
        if [[ -d ./feeds/luci/themes/$pkg ]]; then
            \rm -rf ./feeds/luci/themes/$pkg
        fi
    done

    for pkg in "${packages_net[@]}"; do
        if [[ -d ./feeds/packages/net/$pkg ]]; then
            \rm -rf ./feeds/packages/net/$pkg
        fi
    done

    for pkg in "${packages_utils[@]}"; do
        if [[ -d ./feeds/packages/utils/$pkg ]]; then
            \rm -rf ./feeds/packages/utils/$pkg
        fi
    done

    if [[ -d ./package/istore ]]; then
        \rm -rf ./package/istore
    fi

    if [ -d "$BUILD_DIR/target/linux/qualcommax/base-files/etc/uci-defaults" ]; then
        find "$BUILD_DIR/target/linux/qualcommax/base-files/etc/uci-defaults/" -type f -name "99*.sh" -exec rm -f {} +
    fi
}


update_homeproxy() {
    local repo_url="https://github.com/immortalwrt/homeproxy.git"
    local target_dir="$(get_custom_feed_worktree_dir)/luci-app-homeproxy"

    if [ -d "$target_dir" ]; then
        echo "正在更新 homeproxy..."
        rm -rf "$target_dir"
        if ! git_retry clone --depth 1 "$repo_url" "$target_dir"; then
            echo "错误：从 $repo_url 克隆 homeproxy 仓库失败" >&2
            exit 1
        fi
    fi
}


fetch_lucky_release_index() {
    local directory_url="$1"
    local output_file="$2"
    local index_url="${directory_url%/}/.lucky-browse.json"
    local cache_key
    cache_key="$(date +%s%N)-${RANDOM}"

    # Lucky serves directory JSON at a separate endpoint; Accept alone returns HTML.
    if ! curl_retry -fsSL \
        -H "Accept: application/json" \
        -H "Cache-Control: no-cache" \
        -o "$output_file" \
        "${index_url}?sort=namedirfirst&order=asc&_=${cache_key}"; then
        return 1
    fi

    python3 - "$output_file" <<'PY'
import json
import sys

try:
    with open(sys.argv[1], encoding="utf-8") as stream:
        payload = json.load(stream)
except (OSError, UnicodeError, json.JSONDecodeError) as error:
    print(f"Lucky 目录服务未返回有效 JSON: {error}", file=sys.stderr)
    raise SystemExit(1)

if not isinstance(payload, list):
    print("Lucky 目录服务返回了非数组 JSON。", file=sys.stderr)
    raise SystemExit(1)
PY
}


resolve_latest_lucky_release() {
    local variant="${1:-${LUCKY_VARIANT:-wanji_docker}}"
    local release_base_url="https://release.66666.host"
    local root_index
    local version_index
    local lucky_index

    case "$variant" in
        lucky|wanji|wanji_docker|xiaojv|xiaojv_waf) ;;
        *)
            echo "错误：不支持的 Lucky 变体 '$variant'（仅支持 lucky、wanji、wanji_docker、xiaojv 或 xiaojv_waf）。" >&2
            return 1
            ;;
    esac

    root_index=$(mktemp)
    version_index=$(mktemp)
    lucky_index=$(mktemp)

    if ! fetch_lucky_release_index "$release_base_url/" "$root_index"; then
        echo "错误：无法获取 Lucky 发布目录。" >&2
        rm -f "$root_index" "$version_index" "$lucky_index"
        return 1
    fi

    local release_dir
    release_dir=$(python3 - "$root_index" <<'PY'
import json
import re
import sys

with open(sys.argv[1], encoding="utf-8") as stream:
    entries = json.load(stream)

candidates = [
    entry for entry in entries
    if entry.get("is_dir") and re.fullmatch(r"v[0-9]+(?:\.[0-9]+)+(?:[A-Za-z][0-9A-Za-z._-]*)?", entry.get("name", ""))
]
if not candidates:
    raise SystemExit(1)

def version_key(entry):
    match = re.fullmatch(r"v([0-9]+(?:\.[0-9]+)+)(.*)", entry["name"])
    numbers, suffix = match.groups()
    suffix_key = tuple(
        (1, int(part)) if part.isdigit() else (0, part.lower())
        for part in re.findall(r"[0-9]+|[^0-9]+", suffix)
    )
    return tuple(map(int, numbers.split("."))), not suffix, suffix_key

# Directory mtimes can change when old releases are repackaged.
latest = max(candidates, key=version_key)
print(latest["name"])
PY
    ) || {
        echo "错误：Lucky 发布目录中没有可用版本。" >&2
        rm -f "$root_index" "$version_index" "$lucky_index"
        return 1
    }

    if ! fetch_lucky_release_index "$release_base_url/$release_dir/" "$version_index"; then
        echo "错误：无法获取 Lucky 版本目录 $release_dir。" >&2
        rm -f "$root_index" "$version_index" "$lucky_index"
        return 1
    fi

    local lucky_release_dir
    lucky_release_dir=$(python3 - "$version_index" "$variant" <<'PY'
import json
import re
import sys

with open(sys.argv[1], encoding="utf-8") as stream:
    entries = json.load(stream)

variant = sys.argv[2]
pattern = re.compile(rf"[0-9]+(?:\.[0-9]+)+_{re.escape(variant)}")
candidates = [
    entry for entry in entries
    if entry.get("is_dir") and pattern.fullmatch(entry.get("name", ""))
]
if not candidates:
    raise SystemExit(1)

suffix = f"_{variant}"
latest = max(
    candidates,
    key=lambda entry: tuple(map(int, entry["name"].removesuffix(suffix).split("."))),
)
print(latest["name"])
PY
    ) || {
        echo "错误：$release_dir 中没有 $variant 发布目录。" >&2
        rm -f "$root_index" "$version_index" "$lucky_index"
        return 1
    }

    local lucky_version="${lucky_release_dir%_${variant}}"
    if ! fetch_lucky_release_index "$release_base_url/$release_dir/$lucky_release_dir/" "$lucky_index"; then
        echo "错误：无法获取 Lucky 文件目录 $release_dir/$lucky_release_dir。" >&2
        rm -f "$root_index" "$version_index" "$lucky_index"
        return 1
    fi

    if ! python3 - "$lucky_index" "$lucky_version" "$variant" <<'PY'
import json
import sys

with open(sys.argv[1], encoding="utf-8") as stream:
    entries = json.load(stream)

version = sys.argv[2]
variant = sys.argv[3]
names = {entry.get("name") for entry in entries if not entry.get("is_dir")}
required = (
    {
        f"lucky_{version}_Linux_arm64.tar.gz",
        f"lucky_{version}_Linux_x86_64.tar.gz",
    }
    if variant == "lucky"
    else {
        f"lucky_{version}_Linux_arm64_{variant}.tar.gz",
        f"lucky_{version}_Linux_x86_64_{variant}.tar.gz",
    }
)
missing = required - names
if missing:
    print("缺少 Lucky 架构包: " + ", ".join(sorted(missing)), file=sys.stderr)
    raise SystemExit(1)
PY
    then
        rm -f "$root_index" "$version_index" "$lucky_index"
        return 1
    fi

    rm -f "$root_index" "$version_index" "$lucky_index"
    printf '%s\t%s\t%s\n' "$release_dir" "$lucky_release_dir" "$lucky_version"
}


update_lucky() {
    local lucky_repo_url="https://github.com/gdy666/luci-app-lucky.git"
    local target_custom_feed_dir="$(get_custom_feed_worktree_dir)"
    local lucky_dir="$target_custom_feed_dir/lucky"
    local luci_app_lucky_dir="$target_custom_feed_dir/luci-app-lucky"

    if [ ! -d "$lucky_dir" ] || [ ! -d "$luci_app_lucky_dir" ]; then
        echo "Warning: $lucky_dir 或 $luci_app_lucky_dir 不存在，跳过 lucky 源代码更新。" >&2
    else
        local tmp_dir
        tmp_dir=$(mktemp -d)

        echo "正在从 $lucky_repo_url 稀疏检出 luci-app-lucky 和 lucky..."

        if ! git_retry clone --depth 1 --filter=blob:none --no-checkout "$lucky_repo_url" "$tmp_dir"; then
            echo "错误：从 $lucky_repo_url 克隆仓库失败" >&2
            rm -rf "$tmp_dir"
            return 0
        fi

        pushd "$tmp_dir" >/dev/null
        git_retry sparse-checkout init --cone
        git_retry sparse-checkout set luci-app-lucky lucky || {
            echo "错误：稀疏检出 luci-app-lucky 或 lucky 失败" >&2
            popd >/dev/null
            rm -rf "$tmp_dir"
            return 0
        }
        git_retry checkout --quiet

        \cp -rf "$tmp_dir/luci-app-lucky/." "$luci_app_lucky_dir/"
        \cp -rf "$tmp_dir/lucky/." "$lucky_dir/"

        popd >/dev/null
        rm -rf "$tmp_dir"
        echo "luci-app-lucky 和 lucky 源代码更新完成。"
    fi

    local lucky_conf="$(get_custom_feed_worktree_dir)/lucky/files/luckyuci"
    if [ -f "$lucky_conf" ]; then
        sed -i "s/option enabled '1'/option enabled '0'/g" "$lucky_conf"
        sed -i "s/option logger '1'/option logger '0'/g" "$lucky_conf"
    fi

    local makefile_path="$(get_custom_feed_worktree_dir)/lucky/Makefile"
    if [ ! -f "$makefile_path" ]; then
        echo "Warning: lucky Makefile not found. Skipping." >&2
        return 0
    fi

    local variant="${LUCKY_VARIANT:-wanji_docker}"
    local release_info
    if ! release_info=$(resolve_latest_lucky_release "$variant"); then
        echo "Warning: Lucky 最新版本解析失败，保留上游下载配置。" >&2
        return 0
    fi

    local release_dir
    local lucky_release_dir
    local lucky_version
    IFS=$'\t' read -r release_dir lucky_release_dir lucky_version <<<"$release_info"
    local download_base_url="https://release.66666.host/$release_dir/$lucky_release_dir"

    echo "正在更新 lucky Makefile ($variant): $release_dir/$lucky_release_dir..."
    if ! python3 - "$makefile_path" "$lucky_version" "$download_base_url" "$variant" <<'PY'
import pathlib
import sys

makefile = pathlib.Path(sys.argv[1])
version = sys.argv[2]
download_base_url = sys.argv[3].rstrip("/")
variant = sys.argv[4]
lines = makefile.read_text(encoding="utf-8").splitlines(keepends=True)

pkg_source = (
    "$(PKG_NAME)_$(PKG_VERSION)_Linux_$(LUCKY_ARCH).tar.gz"
    if variant == "lucky"
    else f"$(PKG_NAME)_$(PKG_VERSION)_Linux_$(LUCKY_ARCH)_{variant}.tar.gz"
)
assignments = {
    "PKG_VERSION": version,
    "PKG_SOURCE": pkg_source,
    "PKG_SOURCE_URL": download_base_url,
}
for name, value in assignments.items():
    indexes = [
        index for index, line in enumerate(lines)
        if line.startswith(f"{name}:=")
    ]
    if len(indexes) != 1:
        raise SystemExit(f"Lucky Makefile 中未找到唯一的 {name}")
    lines[indexes[0]] = f"{name}:={value}\n"

makefile.write_text("".join(lines), encoding="utf-8")
PY
    then
        echo "Warning: lucky Makefile 更新失败，保留上游下载逻辑。" >&2
        return 0
    fi

    echo "lucky Makefile 已切换到 $variant 版 Lucky $lucky_version：$download_base_url"
}


remove_attendedsysupgrade() {
    find "$BUILD_DIR/feeds/luci/collections" -name "Makefile" | while read -r makefile; do
        if grep -q "luci-app-attendedsysupgrade" "$makefile"; then
            sed -i "/luci-app-attendedsysupgrade/d" "$makefile"
            echo "Removed luci-app-attendedsysupgrade from $makefile"
        fi
    done
}


fix_mkpkg_format_invalid() {
    local custom_feed_worktree_dir
    custom_feed_worktree_dir=$(get_custom_feed_worktree_dir)

    if [[ $BUILD_DIR =~ "imm-nss" ]]; then
        if [ -f "$custom_feed_worktree_dir/v2ray-geodata/Makefile" ]; then
            sed -i 's/VER)-\$(PKG_RELEASE)/VER)-r\$(PKG_RELEASE)/g' "$custom_feed_worktree_dir/v2ray-geodata/Makefile"
        fi
        if [ -f "$custom_feed_worktree_dir/luci-lib-taskd/Makefile" ]; then
            sed -i 's/>=1\.0\.3-1/>=1\.0\.3-r1/g' "$custom_feed_worktree_dir/luci-lib-taskd/Makefile"
        fi
        if [ -f "$custom_feed_worktree_dir/luci-app-openclash/Makefile" ]; then
            sed -i 's/PKG_RELEASE:=beta/PKG_RELEASE:=1/g' "$custom_feed_worktree_dir/luci-app-openclash/Makefile"
        fi
        if [ -f "$custom_feed_worktree_dir/luci-app-quickstart/Makefile" ]; then
            sed -i 's/PKG_VERSION:=0\.8\.16-1/PKG_VERSION:=0\.8\.16/g' "$custom_feed_worktree_dir/luci-app-quickstart/Makefile"
            sed -i 's/PKG_RELEASE:=$/PKG_RELEASE:=1/g' "$custom_feed_worktree_dir/luci-app-quickstart/Makefile"
        fi
        if [ -f "$custom_feed_worktree_dir/luci-app-store/Makefile" ]; then
            sed -i 's/PKG_VERSION:=0\.1\.27-1/PKG_VERSION:=0\.1\.27/g' "$custom_feed_worktree_dir/luci-app-store/Makefile"
            sed -i 's/PKG_RELEASE:=$/PKG_RELEASE:=1/g' "$custom_feed_worktree_dir/luci-app-store/Makefile"
        fi
    fi
}


trim_openclash_geosite() {
    local custom_feed_worktree_dir
    local geosite_file

    custom_feed_worktree_dir=$(get_custom_feed_worktree_dir)
    geosite_file="$custom_feed_worktree_dir/luci-app-openclash/root/etc/openclash/GeoSite.dat"
    if [ -f "$geosite_file" ]; then
        rm -f "$geosite_file"
        echo "SLIM_OPENCLASH=1: 已移除预置只读 GeoSite.dat（运行时按需自动下载至可写 overlay，节省约 3.3 MiB 压缩空间）。"
    fi
}

trim_openclash_zashboard() {
    local custom_feed_worktree_dir
    local zashboard_dir

    custom_feed_worktree_dir=$(get_custom_feed_worktree_dir)
    zashboard_dir="$custom_feed_worktree_dir/luci-app-openclash/root/usr/share/openclash/ui/zashboard"
    if [ -d "$zashboard_dir" ]; then
        rm -rf -- "$zashboard_dir"
        echo "SLIM_OPENCLASH=1: 已移除预置 zashboard 面板（默认保留 metacubexd，可在 OpenClash 中按需下载其他面板）。"
    fi
}


update_tcping() {
    local tcping_path="$(get_custom_feed_worktree_dir)/tcping/Makefile"
    local url="https://raw.githubusercontent.com/Openwrt-Passwall/openwrt-passwall-packages/refs/heads/main/tcping/Makefile"

    if [ -d "$(dirname "$tcping_path")" ]; then
        echo "正在更新 tcping Makefile..."
        if ! curl_retry -fsSL -o "$tcping_path" "$url"; then
            echo "错误：从 $url 下载 tcping Makefile 失败" >&2
            exit 1
        fi
    fi
}


apply_passwall_tweaks() {
    local chnlist_path="$(get_custom_feed_worktree_dir)/luci-app-passwall/root/usr/share/passwall/rules/chnlist"
    if [ -f "$chnlist_path" ]; then
        >"$chnlist_path"
    fi

    local xray_util_path="$(get_custom_feed_worktree_dir)/luci-app-passwall/luasrc/passwall/util_xray.lua"
    if [ -f "$xray_util_path" ]; then
        sed -i 's/maxRTT = "1s"/maxRTT = "2s"/g' "$xray_util_path"
        sed -i 's/sampling = 3/sampling = 5/g' "$xray_util_path"
    fi
}


update_mosdns_deconfig() {
    local mosdns_conf="$(get_custom_feed_worktree_dir)/luci-app-mosdns/root/etc/config/mosdns"
    if [ -d "${mosdns_conf%/*}" ] && [ -f "$mosdns_conf" ]; then
        sed -i 's/8000/300/g' "$mosdns_conf"
        sed -i 's/5335/5336/g' "$mosdns_conf"
    fi
}


fix_quickstart() {
    local file_path="$(get_custom_feed_worktree_dir)/luci-app-quickstart/luasrc/controller/istore_backend.lua"
    local makefile_path="$(get_custom_feed_worktree_dir)/quickstart/Makefile"
    local luci_makefile_path="$(get_custom_feed_worktree_dir)/luci-app-quickstart/Makefile"
    local url="https://gist.githubusercontent.com/puteulanus/1c180fae6bccd25e57eb6d30b7aa28aa/raw/istore_backend.lua"
    if [ -f "$file_path" ]; then
        echo "正在修复 quickstart..."
        if ! curl_retry -fsSL -o "$file_path" "$url"; then
            echo "错误：从 $url 下载 istore_backend.lua 失败" >&2
            exit 1
        fi
    fi

    if [ -f "$makefile_path" ]; then
        echo "正在固定 quickstart 版本并移除非必要存储依赖..."
        sed -i \
            -e 's/^PKG_VERSION:=.*/PKG_VERSION:=0.17.1-rc20261028/' \
            -e 's/^PKG_HASH:=.*/PKG_HASH:=c2fa6bfe8bc9f7a17f989f43f3103a2cd02314800dcf155989e2ff8f944c8469/' \
            "$makefile_path"
        if ! grep -qF 'ifeq ($(CONFIG_USE_APK),y)' "$makefile_path"; then
            sed -i '/^PKG_BUILD_DIR:=/a\
\
ifeq ($(CONFIG_USE_APK),y)\
PKG_VERSION:=$(subst -rc,_rc,$(PKG_VERSION))\
endif' "$makefile_path"
        fi
        sed -i \
            -e '/^[[:space:]]*DEPENDS:=/,/^[[:space:]]*URL:=/ s/[[:space:]]*+smartmontools-drivedb//g' \
            -e '/^[[:space:]]*DEPENDS:=/,/^[[:space:]]*URL:=/ s/[[:space:]]*+smartmontools//g' \
            -e '/^[[:space:]]*DEPENDS:=/,/^[[:space:]]*URL:=/ s/[[:space:]]*+mdadm//g' \
            -e '/^[[:space:]]*DEPENDS:=/,/^[[:space:]]*URL:=/ s/[[:space:]]*+parted//g' \
            -e '/^[[:space:]]*DEPENDS:=/,/^[[:space:]]*URL:=/ s/[[:space:]]*+e2fsprogs//g' \
            "$makefile_path"
    fi

    if [ -f "$luci_makefile_path" ]; then
        sed -i \
            -e 's/^PKG_VERSION:=.*/PKG_VERSION:=0.17.1-rc20261028-r1/' \
            -e 's/^PKG_RELEASE:=.*/PKG_RELEASE:=/' \
            "$luci_makefile_path"
        if ! grep -qF 'ifeq ($(CONFIG_USE_APK),y)' "$luci_makefile_path"; then
            sed -i '/^PKG_RELEASE:=/a\
\
ifeq ($(CONFIG_USE_APK),y)\
PKG_VERSION:=$(subst -rc,_rc,$(PKG_VERSION))\
endif' "$luci_makefile_path"
        fi
    fi
}


update_oaf_deconfig() {
    local init_path="$(get_custom_feed_worktree_dir)/open-app-filter/files/appfilter.init"
    local conf_path="$(get_custom_feed_worktree_dir)/open-app-filter/files/appfilter.config"
    local uci_def="$(get_custom_feed_worktree_dir)/luci-app-oaf/root/etc/uci-defaults/94_feature_3.0"
    local disable_path="$(get_custom_feed_worktree_dir)/luci-app-oaf/root/etc/uci-defaults/99_disable_oaf"

    if [ -f "$init_path" ] && grep -q '^[[:space:]]*ensure_default_configs$' "$init_path"; then
        sed -i \
            -e '/config appfilter appfilter/,/config macfilter macfilter/ s/option enable 1/option enable 0/' \
            -e '/config macfilter macfilter/,/config record / s/option enable 1/option enable 0/' \
            -e "/config record 'record'/,/config network network/ s/option enable '1'/option enable '0'/" \
            "$init_path"

        if ! grep -Fq 'uci -q get fwx.appfilter.enable' "$init_path"; then
            sed -i '/^[[:space:]]*ensure_default_configs$/a\
\tif [ "$(uci -q get fwx.appfilter.enable)" != "1" ] && [ "$(uci -q get fwx.macfilter.enable)" != "1" ] && [ "$(uci -q get fwx.record.enable)" != "1" ]; then\
\t\treturn 0\
\tfi' "$init_path"
        fi
    fi

    if [ -d "${conf_path%/*}" ] && [ -f "$conf_path" ]; then
        sed -i \
            -e "s/record_enable '1'/record_enable '0'/g" \
            -e "s/disable_hnat '1'/disable_hnat '0'/g" \
            -e "s/auto_load_engine '1'/auto_load_engine '0'/g" \
            "$conf_path"
    fi

    if [ -d "${uci_def%/*}" ] && [ -f "$uci_def" ]; then
        sed -i '/\(disable_hnat\|auto_load_engine\)/d' "$uci_def"

        cat >"$disable_path" <<-EOF
#!/bin/sh
[ "\$(uci get appfilter.global.enable 2>/dev/null)" = "0" ] && {
    /etc/init.d/appfilter disable
    /etc/init.d/appfilter stop
}
EOF
        chmod +x "$disable_path"
    fi
}


fix_easytier_mk() {
    local mk_path="$(get_custom_feed_worktree_dir)/luci-app-easytier/easytier/Makefile"
    if [ -f "$mk_path" ]; then
        sed -i 's/!@(mips||mipsel)/!TARGET_mips \&\& !TARGET_mipsel/g' "$mk_path"
    fi
}


fix_luci_dispatcher_ubus_fork() {
    # uhttpd-mod-ucode loads luci.dispatcher once in the parent process before fork().
    # Connecting to ubus at module import time shares one socket FD across all forked
    # children, causing concurrent legacy Lua/CGI XHR bursts (e.g. OpenClash, EasyTier)
    # to race on session.get() and spuriously return HTTP 403 ("Session expired") or hang.
    local disp_path="$BUILD_DIR/feeds/luci/modules/luci-base/ucode/dispatcher.uc"
    [ -f "$disp_path" ] || return 0
    if grep -q '^let ubus = connect();$' "$disp_path" && grep -q '^dispatch = function(_http, path) {$' "$disp_path"; then
        python3 - "$disp_path" <<'PY'
import pathlib, sys
p = pathlib.Path(sys.argv[1])
s = p.read_text(encoding="utf-8")
s2 = s.replace("let ubus = connect();\n", "let ubus;\n", 1)
s2 = s2.replace("dispatch = function(_http, path) {\n", "dispatch = function(_http, path) {\n\tubus = ubus || connect();\n", 1)
if s2 != s:
    p.write_text(s2, encoding="utf-8")
PY
    fi
}


remove_tweaked_packages() {
    local target_mk="$BUILD_DIR/include/target.mk"
    if [ -f "$target_mk" ]; then
        if grep -q "^DEFAULT_PACKAGES += \$(DEFAULT_PACKAGES.tweak)" "$target_mk"; then
            sed -i 's/DEFAULT_PACKAGES += $(DEFAULT_PACKAGES.tweak)/# DEFAULT_PACKAGES += $(DEFAULT_PACKAGES.tweak)/g' "$target_mk"
        fi
    fi
}
