#!/usr/bin/env bash
# 服务包与运行时默认配置修正。

update_adguardhome() {
    local adguardhome_dir="$(get_custom_feed_package_dir)/luci-app-adguardhome"
    local repo_url="https://github.com/ZqinKing/luci-app-adguardhome.git"

    echo "正在更新 luci-app-adguardhome..."
    rm -rf "$adguardhome_dir" 2>/dev/null

    if ! git_retry clone --depth 1 "$repo_url" "$adguardhome_dir"; then
        echo "错误：从 $repo_url 克隆 luci-app-adguardhome 仓库失败" >&2
        exit 1
    fi
}


set_custom_task() {
    local sh_dir="$BUILD_DIR/package/base-files/files/etc/init.d"
    cat <<'EOF' >"$sh_dir/custom_task"
#!/bin/sh /etc/rc.common
START=99

boot() {
    sed -i '/drop_caches/d' /etc/crontabs/root
    echo "15 3 * * * sync && echo 3 > /proc/sys/vm/drop_caches" >>/etc/crontabs/root

    sed -i '/wireguard_watchdog/d' /etc/crontabs/root

    local wg_ifname=$(wg show | awk '/interface/ {print $2}')

    if [ -n "$wg_ifname" ]; then
        echo "*/15 * * * * /usr/bin/wireguard_watchdog" >>/etc/crontabs/root
        uci set system.@system[0].cronloglevel='9'
        uci commit system
        /etc/init.d/cron restart
    fi

    crontab /etc/crontabs/root
}
EOF
    chmod +x "$sh_dir/custom_task"
}


update_script_priority() {
    local qca_drv_path="$BUILD_DIR/package/feeds/nss_packages/qca-nss-drv/files/qca-nss-drv.init"
    if [ -d "${qca_drv_path%/*}" ] && [ -f "$qca_drv_path" ]; then
        sed -i 's/START=.*/START=88/g' "$qca_drv_path"
    fi

    local pbuf_path="$BUILD_DIR/package/kernel/mac80211/files/qca-nss-pbuf.init"
    if [ -d "${pbuf_path%/*}" ] && [ -f "$pbuf_path" ]; then
        sed -i 's/START=.*/START=89/g' "$pbuf_path"
    fi

    local mosdns_path="$(get_custom_feed_package_dir)/luci-app-mosdns/root/etc/init.d/mosdns"
    if [ -d "${mosdns_path%/*}" ] && [ -f "$mosdns_path" ]; then
        sed -i 's/START=.*/START=94/g' "$mosdns_path"
    fi
}


update_geoip() {
    local geodata_path="$(get_custom_feed_package_dir)/v2ray-geodata/Makefile"
    if [ -d "${geodata_path%/*}" ] && [ -f "$geodata_path" ]; then
        local GEOIP_VER=$(awk -F"=" '/GEOIP_VER:=/ {print $NF}' $geodata_path | grep -oE "[0-9]{1,}")
        if [ -n "$GEOIP_VER" ]; then
            local base_url="https://github.com/v2fly/geoip/releases/download/${GEOIP_VER}"
            local old_SHA256
            if ! old_SHA256=$(wget_retry -qO- "$base_url/geoip.dat.sha256sum" | awk '{print $1}'); then
                echo "错误：从 $base_url/geoip.dat.sha256sum 获取旧的 geoip.dat 校验和失败" >&2
                return 1
            fi
            local new_SHA256
            if ! new_SHA256=$(wget_retry -qO- "$base_url/geoip-only-cn-private.dat.sha256sum" | awk '{print $1}'); then
                echo "错误：从 $base_url/geoip-only-cn-private.dat.sha256sum 获取新的 geoip-only-cn-private.dat 校验和失败" >&2
                return 1
            fi
            if [ -n "$old_SHA256" ] && [ -n "$new_SHA256" ]; then
                if grep -q "$old_SHA256" "$geodata_path"; then
                    sed -i "s|=geoip.dat|=geoip-only-cn-private.dat|g" "$geodata_path"
                    sed -i "s/$old_SHA256/$new_SHA256/g" "$geodata_path"
                fi
            fi
        fi
    fi
}


fix_easytier_lua() {
    local et_dir="$(get_custom_feed_package_dir)/luci-app-easytier"
    local cbi_path="$et_dir/luasrc/model/cbi/easytier.lua"
    local ctrl_path="$et_dir/luasrc/controller/easytier.lua"
    local view_path="$et_dir/luasrc/view/easytier/easytier_status.htm"
    local init_path="$et_dir/root/etc/init.d/easytier"

    if [ -f "$cbi_path" ]; then
        sed -i 's/util.pcdata/xml.pcdata/g' "$cbi_path"
        if ! grep -q 'lumen_stun_rule' "$cbi_path" && grep -q 'mapped_listeners:depends("listenermode", "ON")' "$cbi_path"; then
            python3 - "$cbi_path" <<'PY'
import pathlib, sys
p = pathlib.Path(sys.argv[1])
s = p.read_text(encoding="utf-8")
anchor = 'mapped_listeners:depends("listenermode", "ON")\n'
insert = '''
lumen_stun_rule = s:taboption("privacy", Value, "lumen_stun_rule", "Lumen STUN 穿透规则联动",
        "填写 Lumen Pro「STUN 穿透」中的规则名称（如 ET），公网 IP/端口变化时自动同步到上方映射监听地址并保持 NAT1 P2P 直连。")
lumen_stun_rule.placeholder = "例如: ET（留空不启用）"
lumen_stun_rule:depends("listenermode", "ON")

lumen_stun_proto = s:taboption("privacy", ListValue, "lumen_stun_proto", "Lumen STUN 联动协议",
        "与 Lumen STUN 穿透规则对应的 EasyTier 监听协议。")
lumen_stun_proto:value("udp", "UDP (推荐)")
lumen_stun_proto:value("tcp", "TCP")
lumen_stun_proto.default = "udp"
lumen_stun_proto:depends("lumen_stun_rule", "^.+$")
'''
if anchor in s:
    p.write_text(s.replace(anchor, anchor + insert, 1), encoding="utf-8")
PY
        fi
    fi

    if [ -f "$ctrl_path" ] && ! grep -q '"api_npu"' "$ctrl_path"; then
        python3 - "$ctrl_path" <<'PY'
import pathlib, sys
p = pathlib.Path(sys.argv[1])
s = p.read_text(encoding="utf-8")
anchor = '\tentry({"admin", "vpn", "easytier", "api_status"}, call("act_status")).leaf = true\n'
route = '\tentry({"admin", "vpn", "easytier", "api_npu"}, call("act_npu")).leaf = true\n'
handler = '''
function act_npu()
	luci.http.prepare_content("application/json")
	if nixio.fs.access("/usr/libexec/easytier/npu-accel.sh") then
		local out = safe_exec("/usr/libexec/easytier/npu-accel.sh status 2>/dev/null")
		if out and out ~= "" then
			luci.http.write(out)
			return
		end
	end
	luci.http.write('{"npu_tun_sysfs":0,"sec_dev":0}')
end
'''
if anchor in s:
    s = s.replace(anchor, anchor + route, 1) + handler
    p.write_text(s, encoding="utf-8")
PY
    fi

    if [ -f "$view_path" ] && ! grep -q 'zx_npu_accel_card' "$view_path"; then
        python3 - "$view_path" <<'PY'
import pathlib, sys
p = pathlib.Path(sys.argv[1])
s = p.read_text(encoding="utf-8")
card_anchor = '<div class="et-status-card" id="tun_interface_card" style="display:none;">'
card_html = '''<div class="et-status-card" id="zx_npu_accel_card" style="display:none;">
	<div class="et-service-header">
		<div class="et-service-title">ZX279133 NPU Direct-TUN &amp; BTTL SEC 硬件加速</div>
		<div class="et-status-badge et-status-running" id="zx_npu_badge">
			<span class="et-status-dot"></span>
			<span id="zx_npu_badge_text">硬件就绪</span>
		</div>
	</div>
	<div class="et-metrics-grid" id="zx_npu_metrics"></div>
	<div id="zx_npu_notice" style="display:none;margin-top:8px;padding:8px 12px;border-radius:6px;font-size:12px;background:rgba(255,152,0,0.12);color:var(--warning);"></div>
</div>

'''
poll_anchor = '\tupdateTunInterface(data.crunning, data.no_tun, data.dev_name);\n'
poll_js = '''\tupdateNpuAccel(data.crunning);
'''
fn_anchor = 'var firstLoad = true;\nXHR.poll('
fn_js = '''function updateNpuAccel(coreRunning) {
	var card = document.getElementById('zx_npu_accel_card');
	if (!card) return;
	var xhr = new XMLHttpRequest();
	xhr.open('GET', '<%=url("admin", "vpn", "easytier", "api_npu")%>', true);
	xhr.onload = function() {
		if (xhr.status !== 200) return;
		try {
			var d = JSON.parse(xhr.responseText);
			if (!d || (!d.npu_tun_sysfs && !d.sec_dev)) {
				card.style.display = 'none';
				return;
			}
			card.style.display = 'block';
			var sec = d.bttl_sec || {};
			var badge = document.getElementById('zx_npu_badge');
			var btxt = document.getElementById('zx_npu_badge_text');
			var activeBoth = d.npu_bound && sec.active;
			if (coreRunning && activeBoth) {
				badge.className = 'et-status-badge et-status-running';
				btxt.textContent = 'NPU + BTTL SEC 全硬件加速';
			} else if (coreRunning && (d.npu_bound || sec.active)) {
				badge.className = 'et-status-badge et-status-running';
				btxt.textContent = d.npu_bound ? 'NPU Direct-TUN 已加速' : 'BTTL SEC 已加速';
			} else {
				badge.className = 'et-status-badge et-status-stopped';
				btxt.textContent = coreRunning ? '待绑定' : '待启动';
			}
			function item(lbl, val) {
				return '<div class="et-metric-item"><div class="et-metric-info"><div class="et-metric-label">' + lbl + '</div><div class="et-metric-value">' + val + '</div></div></div>';
			}
			var html = '';
			html += item('NPU Direct-TUN', d.npu_bound ? ('已绑定 ' + d.tun_dev + (d.ppu_armed ? ' (PPU D-04)' : '')) : ('未绑定 (' + (d.tun_dev || 'tun0') + ')'));
			html += item('XDP 直通流量', (d.rx_xmit_packets || 0) + ' pkts · ' + formatBytes(d.rx_xmit_bytes || 0));
			html += item('FIB 路由 / 硬件校验', (d.rx_route_hits || 0) + ' hits · ' + (d.rx_csum_valid || 0) + ' csum');
			html += item('BTTL SEC 硬件加密', sec.active ? ('PD' + (sec.queue_id || 1) + ' · ' + (sec.algorithm || d.encryption_algorithm || 'aes-gcm')) : (d.sec_hw_build ? '就绪 (/dev/zx279133-sec)' : '软件模式'));
			html += item('SEC 加密 / 解密命中', (sec.hw_enc_pkts || 0) + ' / ' + (sec.hw_dec_pkts || 0) + ' pkts');
			html += item('SEC 硬件吞吐量', '↑' + formatBytes(sec.hw_enc_bytes || 0) + ' · ↓' + formatBytes(sec.hw_dec_bytes || 0));
			if (d.lumen_stun_rule) {
				html += item('Lumen STUN 联动', d.lumen_stun_rule + (d.lumen_stun_addr ? (' → ' + d.lumen_stun_addr) : ' (等待探测)'));
			}
			document.getElementById('zx_npu_metrics').innerHTML = html;

			var warn = [];
			if (String(d.no_tun) === '1' || String(d.use_smoltcp) === '1') {
				warn.push('当前启用了无 TUN / smoltcp 用户态协议栈，无法触发 NPU Direct-TUN XDP 加速；建议关闭以释放硬件转发性能。');
			}
			if (d.encryption_algorithm && d.encryption_algorithm !== 'aes-gcm' && d.encryption_algorithm !== 'aes-256-gcm' && d.encryption_algorithm !== 'openssl-aes-gcm' && d.encryption_algorithm !== 'openssl-aes-256-gcm') {
				warn.push('当前加密算法为 ' + d.encryption_algorithm + '，仅 aes-gcm / aes-256-gcm 可触发 BTTL SEC 硬件加解密。');
			}
			var n = document.getElementById('zx_npu_notice');
			if (warn.length) {
				n.textContent = warn.join(' ');
				n.style.display = 'block';
			} else {
				n.style.display = 'none';
			}
		} catch (e) {}
	};
	xhr.send();
}

'''
if card_anchor in s and poll_anchor in s and fn_anchor in s:
    s = s.replace(card_anchor, card_html + card_anchor, 1)
    s = s.replace(fn_anchor, fn_js + fn_anchor, 1)
    s = s.replace(poll_anchor, poll_anchor + poll_js, 1)
    p.write_text(s, encoding="utf-8")
PY
    fi

    if [ -f "$init_path" ] && ! grep -q 'npu-accel.sh' "$init_path"; then
        python3 - "$init_path" <<'PY'
import pathlib, sys
p = pathlib.Path(sys.argv[1])
s = p.read_text(encoding="utf-8")
stop_anchor = 'echo "$(date \'+%Y-%m-%d %H:%M:%S\') easytier : easytier-core 停止运行" >>/tmp/easytier.log'
if stop_anchor in s:
    s = s.replace(
        stop_anchor,
        '[ -x /usr/libexec/easytier/npu-accel.sh ] && /usr/libexec/easytier/npu-accel.sh remove >/dev/null 2>&1\n\t\t\t' + stop_anchor,
        1
    )
# Trigger delayed NPU bind after start_service closes procd instance
start_anchor = 'start_service() {'
if start_anchor in s:
    idx = s.find(start_anchor)
    # Find end of start_service or set_firewall call
    end_marker = 'apply_network_changes'
    pos = s.find(end_marker, idx)
    if pos != -1:
        line_end = s.find('\n', pos)
        if line_end != -1:
            hook = '\n\t[ -x /usr/libexec/easytier/npu-accel.sh ] && (sleep 3; /usr/libexec/easytier/npu-accel.sh apply >/dev/null 2>&1) &'
            s = s[:line_end] + hook + s[line_end:]
p.write_text(s, encoding="utf-8")
PY
    fi
}


fix_openssl_ktls() {
    local config_in="$BUILD_DIR/package/libs/openssl/Config.in"
    if [ -f "$config_in" ]; then
        echo "正在更新 OpenSSL kTLS 配置..."
        sed -i 's/select PACKAGE_kmod-tls/depends on PACKAGE_kmod-tls/g' "$config_in"
        sed -i '/depends on PACKAGE_kmod-tls/a\\tdefault y if PACKAGE_kmod-tls' "$config_in"
    fi
}


netfilter_kmod_clash_include_fixed() {
    local include_netfilter_mk="$1"

    grep -q 'CONFIG_IP_NF_IPTABLES_LEGACY, $(P_V4)ip_tables, ge 6.12' "$include_netfilter_mk" && \
        grep -q 'CONFIG_IP6_NF_IPTABLES_LEGACY, $(P_V6)ip6_tables, ge 6.12' "$include_netfilter_mk" && \
        grep -q 'CONFIG_IP_NF_IPTABLES_LEGACY, xt_standard ipt_icmp xt_tcp xt_udp xt_comment xt_set xt_SET, ge 6.12' "$include_netfilter_mk" && \
        grep -q 'CONFIG_IP6_NF_IPTABLES_LEGACY, ip6t_icmp6, ge 6.12' "$include_netfilter_mk"
}


fix_netfilter_kmod_clash() {
    local include_netfilter_mk="$BUILD_DIR/include/netfilter.mk"
    local netfilter_mk="$BUILD_DIR/package/kernel/linux/modules/netfilter.mk"

    if [ ! -f "$include_netfilter_mk" ]; then
        echo "Netfilter include file not found: $include_netfilter_mk" >&2
        return 1
    fi

    if [ ! -f "$netfilter_mk" ]; then
        echo "Netfilter makefile not found: $netfilter_mk" >&2
        return 1
    fi

    if netfilter_kmod_clash_include_fixed "$include_netfilter_mk" && \
       grep -q 'DEPENDS:=+(!(LINUX_6_12||LINUX_6_18||LINUX_7_3)):kmod-iptables' "$netfilter_mk"; then
        echo "Netfilter kmod clash workaround already applied"
        return 0
    fi

    if grep -q '$(eval $(if $(NF_KMOD),$(call nf_add,NF_IPT,CONFIG_IP_NF_IPTABLES, $(P_V4)ip_tables),))' "$include_netfilter_mk"; then
        echo "Updating NF_IPT mapping for Linux 6.12/6.18..."
        sed -i 's@$(eval $(if $(NF_KMOD),$(call nf_add,NF_IPT,CONFIG_IP_NF_IPTABLES, $(P_V4)ip_tables),))@$(eval $(if $(NF_KMOD),$(call nf_add,NF_IPT,CONFIG_IP_NF_IPTABLES, $(P_V4)ip_tables, lt 6.12),))@' "$include_netfilter_mk"
        sed -i '/CONFIG_IP_NF_IPTABLES, $(P_V4)ip_tables, lt 6\.12)/a$(eval $(if $(NF_KMOD),$(call nf_add,NF_IPT,CONFIG_IP_NF_IPTABLES_LEGACY, $(P_V4)ip_tables, ge 6.12),))' "$include_netfilter_mk"
    fi

    if grep -q '$(eval $(if $(NF_KMOD),,$(call nf_add,IPT_CORE,CONFIG_IP_NF_IPTABLES, xt_standard ipt_icmp xt_tcp xt_udp xt_comment xt_set xt_SET)))' "$include_netfilter_mk"; then
        echo "Updating IPT_CORE userland mapping for Linux 6.12/6.18..."
        sed -i 's@$(eval $(if $(NF_KMOD),,$(call nf_add,IPT_CORE,CONFIG_IP_NF_IPTABLES, xt_standard ipt_icmp xt_tcp xt_udp xt_comment xt_set xt_SET)))@$(eval $(if $(NF_KMOD),,$(call nf_add,IPT_CORE,CONFIG_IP_NF_IPTABLES, xt_standard ipt_icmp xt_tcp xt_udp xt_comment xt_set xt_SET, lt 6.12)))@' "$include_netfilter_mk"
        sed -i '/CONFIG_IP_NF_IPTABLES, xt_standard ipt_icmp xt_tcp xt_udp xt_comment xt_set xt_SET, lt 6\.12))/a$(eval $(if $(NF_KMOD),,$(call nf_add,IPT_CORE,CONFIG_IP_NF_IPTABLES_LEGACY, xt_standard ipt_icmp xt_tcp xt_udp xt_comment xt_set xt_SET, ge 6.12)))' "$include_netfilter_mk"
    fi

    if grep -q '$(eval $(if $(NF_KMOD),$(call nf_add,NF_IPT6,CONFIG_IP6_NF_IPTABLES, $(P_V6)ip6_tables),))' "$include_netfilter_mk"; then
        echo "Updating NF_IPT6 mapping for Linux 6.12/6.18..."
        sed -i 's@$(eval $(if $(NF_KMOD),$(call nf_add,NF_IPT6,CONFIG_IP6_NF_IPTABLES, $(P_V6)ip6_tables),))@$(eval $(if $(NF_KMOD),$(call nf_add,NF_IPT6,CONFIG_IP6_NF_IPTABLES, $(P_V6)ip6_tables, lt 6.12),))@' "$include_netfilter_mk"
        sed -i '/CONFIG_IP6_NF_IPTABLES, $(P_V6)ip6_tables, lt 6\.12)/a$(eval $(if $(NF_KMOD),$(call nf_add,NF_IPT6,CONFIG_IP6_NF_IPTABLES_LEGACY, $(P_V6)ip6_tables, ge 6.12),))' "$include_netfilter_mk"
    fi

    if grep -q '$(eval $(if $(NF_KMOD),,$(call nf_add,IPT_IPV6,CONFIG_IP6_NF_IPTABLES, ip6t_icmp6)))' "$include_netfilter_mk"; then
        echo "Updating IPT_IPV6 userland mapping for Linux 6.12/6.18..."
        sed -i 's@$(eval $(if $(NF_KMOD),,$(call nf_add,IPT_IPV6,CONFIG_IP6_NF_IPTABLES, ip6t_icmp6)))@$(eval $(if $(NF_KMOD),,$(call nf_add,IPT_IPV6,CONFIG_IP6_NF_IPTABLES, ip6t_icmp6, lt 6.12)))@' "$include_netfilter_mk"
        sed -i '/CONFIG_IP6_NF_IPTABLES, ip6t_icmp6, lt 6\.12))/a$(eval $(if $(NF_KMOD),,$(call nf_add,IPT_IPV6,CONFIG_IP6_NF_IPTABLES_LEGACY, ip6t_icmp6, ge 6.12)))' "$include_netfilter_mk"
    fi

    if grep -q 'DEPENDS:=+!LINUX_6_12:kmod-iptables' "$netfilter_mk"; then
        echo "Applying netfilter kmod clash workaround for Linux 6.12/6.18/7.3..."
        sed -i 's/DEPENDS:=+!LINUX_6_12:kmod-iptables/DEPENDS:=+(!(LINUX_6_12||LINUX_6_18||LINUX_7_3)):kmod-iptables/' "$netfilter_mk"
    fi

    if grep -q 'DEPENDS:=+(!LINUX_6_12&&!LINUX_6_18):kmod-iptables' "$netfilter_mk"; then
        echo "Normalizing netfilter kmod clash workaround expression..."
        sed -i 's/DEPENDS:=+(!LINUX_6_12\&\&!LINUX_6_18):kmod-iptables/DEPENDS:=+(!(LINUX_6_12||LINUX_6_18||LINUX_7_3)):kmod-iptables/' "$netfilter_mk"
    fi

    if grep -q 'DEPENDS:=+(!(LINUX_6_12||LINUX_6_18)):kmod-iptables' "$netfilter_mk"; then
        echo "Extending netfilter kmod clash workaround to Linux 7.3..."
        sed -i 's/DEPENDS:=+(!(LINUX_6_12||LINUX_6_18)):kmod-iptables/DEPENDS:=+(!(LINUX_6_12||LINUX_6_18||LINUX_7_3)):kmod-iptables/' "$netfilter_mk"
    fi

    if grep -q 'DEPENDS:=+kmod-iptables' "$netfilter_mk"; then
        echo "Applying netfilter kmod clash workaround for Linux 6.12/6.18/7.3..."
        sed -i 's/DEPENDS:=+kmod-iptables/DEPENDS:=+(!(LINUX_6_12||LINUX_6_18||LINUX_7_3)):kmod-iptables/' "$netfilter_mk"
    fi

    if grep -q 'DEPENDS:=+(!(LINUX_6_12||LINUX_6_18||LINUX_7_3)):kmod-iptables' "$netfilter_mk"; then
        if netfilter_kmod_clash_include_fixed "$include_netfilter_mk"; then
            return 0
        fi

        echo "Netfilter include clash workaround target not found in $include_netfilter_mk" >&2
        return 1
    fi

    if netfilter_kmod_clash_include_fixed "$include_netfilter_mk"; then
        echo "Netfilter kmod-iptables dependency target not present; include workaround already applied"
        return 0
    fi

    echo "Netfilter kmod clash workaround target not found in $netfilter_mk" >&2
    return 1
}


install_pbr_cmcc() {
    local pbr_pkg_dir="$BUILD_DIR/package/feeds/packages/pbr"
    local pbr_dir="$pbr_pkg_dir/files/usr/share/pbr"
    local pbr_conf="$pbr_pkg_dir/files/etc/config/pbr"
    local pbr_makefile="$pbr_pkg_dir/Makefile"

    if [ -d "$pbr_pkg_dir" ]; then
        echo "正在安装 PBR CMCC 配置文件..."
        install -Dm644 "$BASE_PATH/patches/pbr.user.cmcc" "$pbr_dir/pbr.user.cmcc"
        install -Dm644 "$BASE_PATH/patches/pbr.user.cmcc6" "$pbr_dir/pbr.user.cmcc6"

        if [ -f "$pbr_makefile" ]; then
            if ! grep -q "pbr.user.cmcc" "$pbr_makefile"; then
                echo "正在修改 PBR Makefile 添加安装规则..."
                sed -i '/pbr.user.netflix.*\$(1)/a\
	$(INSTALL_DATA) ./files/usr/share/pbr/pbr.user.cmcc $(1)/usr/share/pbr/pbr.user.cmcc\
	$(INSTALL_DATA) ./files/usr/share/pbr/pbr.user.cmcc6 $(1)/usr/share/pbr/pbr.user.cmcc6' "$pbr_makefile"
            fi
        fi
    fi

    if [ -f "$pbr_conf" ]; then
        if ! grep -q "pbr.user.cmcc" "$pbr_conf"; then
            echo "正在添加 PBR CMCC 配置条目..."
            sed -i "/option path '\/usr\/share\/pbr\/pbr.user.netflix'/,/option enabled '0'/{
                /option enabled '0'/a\\
\\
config include\\
	option path '/usr/share/pbr/pbr.user.cmcc'\\
	option enabled '0'\\
\\
config include\\
	option path '/usr/share/pbr/pbr.user.cmcc6'\\
	option enabled '0'
            }" "$pbr_conf"
        fi
    fi
}


fix_pbr_ip_forward() {
    local pbr_pkg_dir="$BUILD_DIR/package/feeds/packages/pbr"
    local pbr_init_script="$pbr_pkg_dir/files/etc/init.d/pbr"

    if [ ! -d "$pbr_pkg_dir" ]; then
        echo "PBR package directory not found: $pbr_pkg_dir"
        return 1
    fi

    if [ ! -f "$pbr_init_script" ]; then
        echo "PBR init script not found: $pbr_init_script"
        return 1
    fi

    # 已包含 enabled 判断时无需重复修正。
    if grep -q '\[ -n "$enabled" \] && \[ -n "$strict_enforcement" \]' "$pbr_init_script"; then
        echo "PBR IP Forward fix already applied"
        return 0
    fi

    # 上游代码已变化时直接跳过。
    if ! grep -q '\[ -n "$strict_enforcement" \] && \[ "$(cat /proc/sys/net/ipv4/ip_forward)"' "$pbr_init_script"; then
        echo "PBR IP Forward: 未找到需要修复的代码，可能上游已修复或此版本无此问题"
        return 0
    fi

    echo "正在应用 PBR IP Forward 修复..."
    # strict_enforcement 生效前先确认 pbr 已启用。
    sed -i 's/\[ -n "\$strict_enforcement" \] && \[ "\$(cat \/proc\/sys\/net\/ipv4\/ip_forward)"/\[ -n "\$enabled" \] \&\& \[ -n "\$strict_enforcement" \] \&\& \[ "\$(cat \/proc\/sys\/net\/ipv4\/ip_forward)"/' "$pbr_init_script"

    if grep -q '\[ -n "$enabled" \] && \[ -n "$strict_enforcement" \]' "$pbr_init_script"; then
        echo "PBR IP Forward 修复应用成功"
        return 0
    else
        echo "修复应用失败：未找到预期的修复内容"
        return 1
    fi
}

fix_quectel_cm() {
    local makefile_path="$BUILD_DIR/package/feeds/packages/quectel-cm/Makefile"
    local cmake_patch_path="$BUILD_DIR/package/feeds/packages/quectel-cm/patches/020-cmake.patch"

    if [ -f "$makefile_path" ]; then
        echo "正在修复 quectel-cm Makefile..."

        sed -i '/^PKG_SOURCE:=/d' "$makefile_path"
        sed -i '/^PKG_SOURCE_URL:=@IMMORTALWRT/d' "$makefile_path"
        sed -i '/^PKG_HASH:=/d' "$makefile_path"

        sed -i '/^PKG_RELEASE:=/a\
\
PKG_SOURCE_PROTO:=git\
PKG_SOURCE_URL:=https://github.com/Carton32/quectel-CM.git\
PKG_SOURCE_VERSION:=$(PKG_VERSION)\
PKG_MIRROR_HASH:=skip' "$makefile_path"

        sed -i 's/^PKG_RELEASE:=2$/PKG_RELEASE:=3/' "$makefile_path"

        echo "quectel-cm Makefile 修复完成。"
    fi

    if [ -f "$cmake_patch_path" ]; then
        sed -i 's/-cmake_minimum_required(VERSION 2\.4)$/-cmake_minimum_required(VERSION 2.4) /' "$cmake_patch_path"
        sed -i 's/project(quectel-CM)$/project(quectel-CM) /' "$cmake_patch_path"
    fi
}


set_nginx_default_config() {
    local nginx_config_path="$BUILD_DIR/feeds/packages/net/nginx-util/files/nginx.config"
    if [ -f "$nginx_config_path" ]; then
        cat >"$nginx_config_path" <<EOF
config main 'global'
        option uci_enable 'true'

config server '_lan'
        list listen '443 ssl default_server'
        list listen '[::]:443 ssl default_server'
        option server_name '_lan'
        list include 'restrict_locally'
        list include 'conf.d/*.locations'
        option uci_manage_ssl 'self-signed'
        option ssl_certificate '/etc/nginx/conf.d/_lan.crt'
        option ssl_certificate_key '/etc/nginx/conf.d/_lan.key'
        option ssl_session_cache 'shared:SSL:32k'
        option ssl_session_timeout '64m'
        option access_log 'off; # logd openwrt'

config server 'http_only'
        list listen '80'
        list listen '[::]:80'
        option server_name 'http_only'
        list include 'conf.d/*.locations'
        option access_log 'off; # logd openwrt'
EOF
    fi

    local nginx_template="$BUILD_DIR/feeds/packages/net/nginx-util/files/uci.conf.template"
    if [ -f "$nginx_template" ]; then
        if ! grep -q "client_body_in_file_only clean;" "$nginx_template"; then
            sed -i "/client_max_body_size 128M;/a\\
\tclient_body_in_file_only clean;\\
\tclient_body_temp_path /mnt/tmp;" "$nginx_template"
        fi
    fi

    local luci_support_script="$BUILD_DIR/feeds/packages/net/nginx/files-luci-support/60_nginx-luci-support"

    if [ -f "$luci_support_script" ]; then
        if ! grep -q "client_body_in_file_only off;" "$luci_support_script"; then
            echo "正在为 Nginx ubus location 配置应用修复..."
            sed -i "/ubus_parallel_req 2;/a\\        client_body_in_file_only off;\\n        client_max_body_size 1M;" "$luci_support_script"
        fi
    fi
}


update_uwsgi_limit_as() {
    local cgi_io_ini="$BUILD_DIR/feeds/packages/net/uwsgi/files-luci-support/luci-cgi_io.ini"
    local webui_ini="$BUILD_DIR/feeds/packages/net/uwsgi/files-luci-support/luci-webui.ini"

    if [ -f "$cgi_io_ini" ]; then
        sed -i 's/^limit-as = .*/limit-as = 8192/g' "$cgi_io_ini"
    fi

    if [ -f "$webui_ini" ]; then
        sed -i 's/^limit-as = .*/limit-as = 8192/g' "$webui_ini"
    fi
}
