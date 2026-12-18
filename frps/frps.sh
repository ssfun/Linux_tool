#!/bin/bash

#####################################################
# ssfun's Linux Tool For FRPS
# Author: ssfun
# Date: 2026-12-18
# Version: 2.0.0
#####################################################

# 颜色定义
plain='\033[0m'
red='\033[0;31m'
green='\033[0;32m'
yellow='\033[0;33m'
blue='\033[1;34m'

# GitHub 加速前缀, 可通过 -p/--proxy 或环境变量 GITHUB_PROXY (兼容旧变量 PPOXY_URL) 设置
# 用法:
#   bash <(curl -sL https://raw.githubusercontent.com/ssfun/Linux_tool/main/frps/frps.sh) -p https://proxy.com
#   GITHUB_PROXY=https://proxy.com bash <(curl -sL https://raw.githubusercontent.com/ssfun/Linux_tool/main/frps/frps.sh)
GITHUB_PROXY="${GITHUB_PROXY:-${PPOXY_URL:-}}"

# FRPS 常量定义
FRPS_REPO='fatedier/frp'
FRPS_BINARY='/usr/local/bin/frps'
FRPS_CONFIG_DIR='/usr/local/etc/frps'
FRPS_CONFIG_FILE='/usr/local/etc/frps/frps.toml'
FRPS_SERVICE_NAME='frps'
FRPS_SERVICE_FILE='/etc/systemd/system/frps.service'

# 运行环境与版本缓存
ARCH=''
_CACHED_LATEST_TAG=''
_VERSION_FETCH_DONE=''

# FRPS 状态定义
declare -r FRPS_STATUS_RUNNING=1
declare -r FRPS_STATUS_NOT_RUNNING=0
declare -r FRPS_STATUS_NOT_INSTALL=255

# 日志与输出工具
LOGE() {
    echo -e "${red}[错误] $*${plain}" >&2
}

LOGW() {
    echo -e "${yellow}[警告] $*${plain}"
}

LOGI() {
    echo -e "${green}[信息] $*${plain}"
}

LOGD() {
    echo -e "${yellow}[调试] $*${plain}"
}

echo_info() {
    local label="$1" value="$2" color="${3:-$green}"
    echo -e "[信息] ${label}: ${color}${value}${plain}"
}

trim_whitespace() {
    local s="${1:-}"
    s="${s#"${s%%[![:space:]]*}"}"
    s="${s%"${s##*[![:space:]]}"}"
    printf '%s' "${s}"
}

confirm() {
    local prompt="$1" default="${2:-}" temp=""
    if [[ -n "${default}" ]]; then
        read -r -p "${prompt} [y/n, 默认 ${default}]: " temp || return 1
        temp="$(trim_whitespace "${temp}")"
        [[ -z "${temp}" ]] && temp="${default}"
    else
        read -r -p "${prompt} [y/n]: " temp || return 1
        temp="$(trim_whitespace "${temp}")"
    fi
    case "${temp}" in
        y|Y|yes|YES|Yes) return 0 ;;
        *) return 1 ;;
    esac
}

toml_escape() {
    local s="${1:-}"
    s="${s//\\/\\\\}"
    s="${s//\"/\\\"}"
    s="${s//$'\t'/\\t}"
    s="${s//$'\r'/\\r}"
    s="${s//$'\n'/\\n}"
    printf '%s' "${s}"
}

format_bytes() {
    awk -v b="${1:-0}" 'BEGIN {
        if (b >= 1073741824) printf "%.2f GB", b/1073741824
        else if (b >= 1048576) printf "%.2f MB", b/1048576
        else if (b >= 1024) printf "%.2f KB", b/1024
        else printf "%.0f B", b
    }'
}

generate_token() {
    local token=""
    if command -v openssl >/dev/null 2>&1; then
        token="$(openssl rand -hex 16 2>/dev/null)"
    fi
    if [[ -z "${token}" && -r /dev/urandom ]]; then
        token="$(LC_ALL=C tr -dc 'A-Za-z0-9' < /dev/urandom 2>/dev/null | head -c 32)"
    fi
    if [[ -z "${token}" ]]; then
        token="$(date +%s%N 2>/dev/null || date +%s)_$$_${RANDOM}${RANDOM}"
    fi
    printf '%s' "${token}"
}

is_valid_port() {
    local val
    val="$(trim_whitespace "${1:-}")"
    [[ "${val}" =~ ^[0-9]+$ ]] || return 1
    (( 10#${val} >= 1 && 10#${val} <= 65535 ))
}

read_port() {
    local prompt="$1" var_name="$2" label="$3" default_val="${4:-}" input val
    while true; do
        if [[ -n "${default_val}" ]]; then
            read -r -p "${prompt} [默认 ${default_val}]: " input || return 1
        else
            read -r -p "${prompt}: " input || return 1
        fi
        val="$(trim_whitespace "${input}")"
        if [[ -z "${val}" && -n "${default_val}" ]]; then
            val="${default_val}"
        fi
        if is_valid_port "${val}"; then
            printf -v "${var_name}" '%d' "$((10#${val}))"
            return 0
        fi
        LOGE "${label} 必须是 1-65535 之间的整数，请重新输入"
    done
}

read_positive_int() {
    local prompt="$1" var_name="$2" label="$3" default_val="$4" max_val="${5:-65535}" input val
    while true; do
        read -r -p "${prompt} [默认 ${default_val}]: " input || return 1
        val="$(trim_whitespace "${input}")"
        [[ -z "${val}" ]] && val="${default_val}"
        if [[ "${val}" =~ ^[0-9]+$ ]] && (( 10#${val} >= 1 && 10#${val} <= max_val )); then
            printf -v "${var_name}" '%d' "$((10#${val}))"
            return 0
        fi
        LOGE "${label} 必须是 1-${max_val} 之间的整数，请重新输入"
    done
}

normalize_github_proxy() {
    local proxy
    proxy="$(trim_whitespace "${1:-}")"
    [[ -z "${proxy}" ]] && return 0
    if [[ "${proxy}" != http://* && "${proxy}" != https://* ]]; then
        proxy="https://${proxy}"
    fi
    [[ "${proxy}" != */ ]] && proxy="${proxy}/"
    printf '%s' "${proxy}"
}

github_url() {
    printf '%s%s' "${GITHUB_PROXY}" "$1"
}

curl_ua() {
    curl -A "Linux_tool" "$@"
}

print_usage() {
    cat <<EOF
用法: $0 [选项]

选项:
  -p, --proxy <URL>   设置 GitHub 加速代理前缀 (例如: https://proxy.example.com)
  -h, --help          显示此帮助信息

环境变量:
  GITHUB_PROXY        同 --proxy (兼容旧变量 PPOXY_URL)
EOF
}

parse_args() {
    local proxy="${GITHUB_PROXY:-}"
    while [[ $# -gt 0 ]]; do
        case "$1" in
            -p|--proxy)
                if [[ -z "${2:-}" || "$2" == -* ]]; then
                    LOGE "参数 $1 需要代理地址，例如: -p https://proxy.example.com"
                    exit 1
                fi
                proxy="$2"
                shift 2
                ;;
            -p=*|--proxy=*)
                proxy="${1#*=}"
                shift
                ;;
            -h|--help)
                print_usage
                exit 0
                ;;
            *)
                LOGW "忽略未知参数: $1"
                shift
                ;;
        esac
    done
    GITHUB_PROXY="$(normalize_github_proxy "${proxy}")"
}

# 检查 root 用户
check_root() {
    if [[ ${EUID} -ne 0 ]]; then
        LOGE "必须使用 root 用户运行此脚本"
        exit 1
    fi
}

# 检查 systemd
check_systemd() {
    if ! command -v systemctl >/dev/null 2>&1; then
        LOGE "当前系统未检测到 systemctl (systemd)，无法管理 FRPS 服务"
        return 1
    fi
    if [[ ! -d /run/systemd/system ]]; then
        LOGW "当前环境似乎未以 systemd 作为 PID 1，systemctl 操作可能失败"
    fi
    return 0
}

# 检查并安装基础依赖 (curl, tar)
check_dependencies() {
    local missing=()
    command -v curl >/dev/null 2>&1 || missing+=("curl")
    command -v tar >/dev/null 2>&1 || missing+=("tar")
    [[ ${#missing[@]} -eq 0 ]] && return 0

    LOGW "缺少依赖工具: ${missing[*]}，尝试自动安装..."
    if command -v apt-get >/dev/null 2>&1; then
        apt-get update -y && apt-get install -y "${missing[@]}"
    elif command -v dnf >/dev/null 2>&1; then
        dnf install -y "${missing[@]}"
    elif command -v yum >/dev/null 2>&1; then
        yum install -y "${missing[@]}"
    elif command -v apk >/dev/null 2>&1; then
        apk add --no-cache "${missing[@]}"
    else
        LOGE "无法自动安装缺少的依赖 (${missing[*]})，请手动安装后重试"
        return 1
    fi
}

# 获取系统架构
get_arch() {
    local raw_arch
    raw_arch="$(uname -m)"
    case "${raw_arch}" in
        x86_64|x64|amd64)
            ARCH="amd64"
            ;;
        aarch64|arm64)
            ARCH="arm64"
            ;;
        armv7l|armv6l|arm)
            ARCH="arm"
            ;;
        i386|i686|386)
            ARCH="386"
            ;;
        riscv64)
            ARCH="riscv64"
            ;;
        *)
            LOGE "不支持的系统架构: ${raw_arch}"
            return 1
            ;;
    esac
    LOGI "系统架构: ${raw_arch} -> ${ARCH}"
}

# 从 URL / HTTP 响应头 / HTML 中提取 releases/tag/vX.Y.Z
_extract_release_tag() {
    sed -n 's#.*releases/tag/\(v[^/"[:space:]#<>]*\).*#\1#p' | head -n1
}

_fetch_tag_from_github_latest() {
    local tag
    tag="$(curl_ua -sSL -m 15 -D - "$1" 2>/dev/null | tr -d '\r' | _extract_release_tag)"
    [[ -n "${tag}" ]] && { printf '%s' "${tag}"; return 0; }
    return 1
}

_fetch_tag_from_github_api() {
    local tag
    tag="$(curl_ua -sSL -m 10 -H "Accept: application/vnd.github+json" "$1" 2>/dev/null \
        | sed -n 's/.*"tag_name": *"\([^"]*\)".*/\1/p' | head -n1)"
    [[ -n "${tag}" ]] && { printf '%s' "${tag}"; return 0; }
    return 1
}

# 在当前 shell 填充 _CACHED_LATEST_TAG (禁止放进子 shell $() 调用, 否则缓存丢失)
ensure_latest_version() {
    if [[ -n "${_VERSION_FETCH_DONE}" ]]; then
        [[ -n "${_CACHED_LATEST_TAG}" ]]
        return
    fi
    _VERSION_FETCH_DONE=1
    _CACHED_LATEST_TAG=""

    local url urls=()
    urls+=("$(github_url "https://github.com/${FRPS_REPO}/releases/latest")")
    urls+=("$(github_url "https://api.github.com/repos/${FRPS_REPO}/releases/latest")")
    if [[ -n "${GITHUB_PROXY}" ]]; then
        urls+=("https://github.com/${FRPS_REPO}/releases/latest")
        urls+=("https://api.github.com/repos/${FRPS_REPO}/releases/latest")
    fi

    for url in "${urls[@]}"; do
        if [[ "${url}" == *"/api.github.com/"* ]]; then
            _CACHED_LATEST_TAG="$(_fetch_tag_from_github_api "${url}")" && return 0
        else
            _CACHED_LATEST_TAG="$(_fetch_tag_from_github_latest "${url}")" && return 0
        fi
    done
    return 1
}

clear_version_cache() {
    _CACHED_LATEST_TAG=""
    _VERSION_FETCH_DONE=""
}

get_installed_version() {
    [[ -x "${FRPS_BINARY}" ]] || return 1
    "${FRPS_BINARY}" --version 2>/dev/null \
        | grep -Eo '[0-9]+\.[0-9]+\.[0-9]+([.-][0-9A-Za-z.+-]+)?' \
        | head -n1
}

# 检查 FRPS 状态
check_frps_status() {
    if [[ ! -f "${FRPS_BINARY}" && ! -f "${FRPS_SERVICE_FILE}" ]]; then
        return ${FRPS_STATUS_NOT_INSTALL}
    fi
    if systemctl is-active --quiet "${FRPS_SERVICE_NAME}" 2>/dev/null; then
        return ${FRPS_STATUS_RUNNING}
    fi
    return ${FRPS_STATUS_NOT_RUNNING}
}

show_enable_status() {
    if systemctl is-enabled --quiet "${FRPS_SERVICE_NAME}" 2>/dev/null; then
        echo_info "FRPS 开机自启" "是"
    else
        echo_info "FRPS 开机自启" "否" "${yellow}"
    fi
}

print_latest_version() {
    local latest="$1"
    if [[ -n "${latest}" ]]; then
        echo_info "FRPS 最新版本" "v${latest}"
    else
        echo_info "FRPS 最新版本" "获取失败" "${yellow}"
    fi
}

# 显示 FRPS 状态
show_frps_status() {
    check_frps_status
    local status=$?
    local version="" latest_version="" start_time=""

    if [[ ${status} -ne ${FRPS_STATUS_NOT_INSTALL} ]]; then
        version="$(get_installed_version)"
    fi
    ensure_latest_version
    latest_version="${_CACHED_LATEST_TAG#v}"

    case ${status} in
        ${FRPS_STATUS_RUNNING})
            echo_info "FRPS 状态" "已运行"
            if [[ -n "${version}" ]]; then
                echo_info "FRPS 当前版本" "v${version}"
            else
                echo_info "FRPS 当前版本" "无法获取" "${red}"
            fi
            print_latest_version "${latest_version}"
            if [[ -n "${version}" && -n "${latest_version}" && "${version}" != "${latest_version}" ]]; then
                echo_info "发现新版本" "建议更新至 v${latest_version}" "${yellow}"
            fi
            show_enable_status
            start_time="$(systemctl show -p ActiveEnterTimestamp --value "${FRPS_SERVICE_NAME}" 2>/dev/null)"
            if [[ -n "${start_time}" ]]; then
                echo_info "FRPS 启动时间" "${start_time}"
            fi
            ;;
        ${FRPS_STATUS_NOT_RUNNING})
            echo_info "FRPS 状态" "未运行" "${yellow}"
            if [[ ! -f "${FRPS_BINARY}" || ! -f "${FRPS_SERVICE_FILE}" ]]; then
                LOGW "检测到 FRPS 安装不完整 (二进制或 systemd 服务文件缺失)"
            fi
            if [[ -n "${version}" ]]; then
                echo_info "FRPS 当前版本" "v${version}"
            else
                echo_info "FRPS 当前版本" "无法获取" "${red}"
            fi
            print_latest_version "${latest_version}"
            if [[ -n "${version}" && -n "${latest_version}" && "${version}" != "${latest_version}" ]]; then
                echo_info "发现新版本" "建议更新至 v${latest_version}" "${yellow}"
            fi
            show_enable_status
            ;;
        ${FRPS_STATUS_NOT_INSTALL})
            echo_info "FRPS 状态" "未安装" "${red}"
            print_latest_version "${latest_version}"
            ;;
    esac
}

# 配置 GitHub 加速代理 (可选)
configure_github_proxy() {
    local input=""
    if [[ -n "${GITHUB_PROXY}" ]]; then
        LOGI "当前已配置 GitHub 加速代理: ${GITHUB_PROXY}"
        if ! confirm "是否修改当前代理地址?" "n"; then
            return 0
        fi
    else
        if ! confirm "是否设置 GitHub 加速代理?" "n"; then
            return 0
        fi
    fi

    read -r -p "请输入代理地址 (例如: https://proxy.example.com, 留空则清除代理): " input || return 1
    GITHUB_PROXY="$(normalize_github_proxy "${input}")"
    clear_version_cache
    if [[ -n "${GITHUB_PROXY}" ]]; then
        LOGI "已设置 GitHub 加速代理: ${GITHUB_PROXY}"
    else
        LOGI "已清除 GitHub 加速代理"
    fi
}

# 校验下载压缩包的 SHA-256
verify_archive_checksum() {
    local archive_path="$1" asset_name="$2" checksums_url="$3" temp_dir="$4"
    local checksum_file="${temp_dir}/frp_sha256_checksums.txt"
    local expected_hash="" actual_hash=""

    if ! curl_ua -fsSL --retry 2 --retry-delay 2 -m 20 -o "${checksum_file}" "${checksums_url}"; then
        LOGW "未能下载官方校验文件 (frp_sha256_checksums.txt)"
        if confirm "是否跳过 SHA-256 校验继续安装?" "n"; then
            return 0
        fi
        LOGE "已取消安装"
        return 1
    fi

    expected_hash="$(awk -v target="${asset_name}" '
        {
            name = $2
            sub(/\r$/, "", name)
            sub(/^\*/, "", name)
            sub(/^.*\//, "", name)
            if (name == target) {
                print tolower($1)
                exit
            }
        }
    ' "${checksum_file}")"

    if [[ -z "${expected_hash}" ]]; then
        LOGW "校验文件中未找到 ${asset_name} 的记录"
        if confirm "是否跳过 SHA-256 校验继续安装?" "n"; then
            return 0
        fi
        LOGE "已取消安装"
        return 1
    fi

    if command -v sha256sum >/dev/null 2>&1; then
        actual_hash="$(sha256sum "${archive_path}" | awk '{print tolower($1)}')"
    elif command -v shasum >/dev/null 2>&1; then
        actual_hash="$(shasum -a 256 "${archive_path}" | awk '{print tolower($1)}')"
    else
        LOGW "系统未安装 sha256sum 或 shasum，跳过校验"
        return 0
    fi

    if [[ "${actual_hash}" != "${expected_hash}" ]]; then
        LOGE "SHA-256 校验失败！"
        LOGE "期望值: ${expected_hash}"
        LOGE "实际值: ${actual_hash}"
        return 1
    fi

    LOGI "SHA-256 校验通过"
    return 0
}

# 下载并原子安装 FRPS 二进制文件
install_frps_binary() {
    local version_tag="$1"
    local version_num="${version_tag#v}"
    local asset_name="frp_${version_num}_linux_${ARCH}.tar.gz"
    local download_link checksums_link temp_dir archive_path extracted_bin new_binary_path
    local curl_stats size_download speed_download time_total

    if [[ -z "${version_tag}" || -z "${version_num}" ]]; then
        LOGE "获取 FRPS 版本信息失败"
        return 1
    fi

    temp_dir="$(mktemp -d)" || { LOGE "创建临时目录失败"; return 1; }
    archive_path="${temp_dir}/${asset_name}"
    new_binary_path="${FRPS_BINARY}.new"

    download_link="$(github_url "https://github.com/${FRPS_REPO}/releases/download/${version_tag}/${asset_name}")"
    checksums_link="$(github_url "https://github.com/${FRPS_REPO}/releases/download/${version_tag}/frp_sha256_checksums.txt")"

    LOGI "开始下载 FRPS ${version_tag} (${ARCH})..."
    LOGD "下载地址: ${download_link}"
    if ! curl_stats="$(curl_ua -fL --retry 3 --retry-delay 2 --connect-timeout 15 \
        -o "${archive_path}" \
        -w "%{size_download} %{speed_download} %{time_total}" \
        "${download_link}")"; then
        rm -rf "${temp_dir}"
        LOGE "FRPS 下载失败"
        return 1
    fi
    read -r size_download speed_download time_total <<< "${curl_stats}"
    LOGI "下载完成: $(format_bytes "${size_download}"), 平均速度: $(format_bytes "${speed_download}")/s, 耗时: ${time_total}s"

    if ! verify_archive_checksum "${archive_path}" "${asset_name}" "${checksums_link}" "${temp_dir}"; then
        rm -rf "${temp_dir}"
        return 1
    fi

    if ! tar -xzf "${archive_path}" -C "${temp_dir}"; then
        rm -rf "${temp_dir}"
        LOGE "FRPS 压缩包解压失败"
        return 1
    fi

    extracted_bin="${temp_dir}/frp_${version_num}_linux_${ARCH}/frps"
    if [[ ! -f "${extracted_bin}" ]]; then
        extracted_bin="$(find "${temp_dir}" -maxdepth 3 -type f -name 'frps' | head -n1)"
    fi
    if [[ -z "${extracted_bin}" || ! -f "${extracted_bin}" ]]; then
        rm -rf "${temp_dir}"
        LOGE "解压结果中未找到 frps 可执行文件"
        return 1
    fi

    chmod 755 "${extracted_bin}"
    if ! "${extracted_bin}" --version >/dev/null 2>&1; then
        rm -rf "${temp_dir}"
        LOGE "下载的 frps 二进制文件无法在当前架构 (${ARCH}) 上执行"
        return 1
    fi

    if ! install -m 755 "${extracted_bin}" "${new_binary_path}"; then
        rm -f "${new_binary_path}"
        rm -rf "${temp_dir}"
        LOGE "安装 FRPS 二进制文件失败"
        return 1
    fi

    if ! mv -f "${new_binary_path}" "${FRPS_BINARY}"; then
        rm -f "${new_binary_path}"
        rm -rf "${temp_dir}"
        LOGE "替换 FRPS 二进制文件失败"
        return 1
    fi

    rm -rf "${temp_dir}"
    LOGI "FRPS ${version_tag} 二进制文件安装完成"
}

# 校验 FRPS 配置文件 (使用上游 frps verify 严格模式)
validate_frps_config() {
    local config_path="${1:-${FRPS_CONFIG_FILE}}"
    if [[ ! -x "${FRPS_BINARY}" ]]; then
        LOGE "未找到可执行文件: ${FRPS_BINARY}"
        return 1
    fi
    if [[ ! -f "${config_path}" ]]; then
        LOGE "未找到配置文件: ${config_path}"
        return 1
    fi
    if ! "${FRPS_BINARY}" verify -c "${config_path}"; then
        LOGE "FRPS 配置文件校验失败: ${config_path}"
        return 1
    fi
    LOGI "FRPS 配置文件校验通过"
    return 0
}

# 配置 FRPS systemd 服务 (遵循上游建议与现代 systemd 规范)
configure_frps_service() {
    LOGI "正在配置 FRPS systemd 服务..."
    cat <<EOF >"${FRPS_SERVICE_FILE}"
[Unit]
Description=Frp Server Service
Documentation=https://gofrp.org
After=network.target nss-lookup.target
Wants=network.target

[Service]
Type=simple
ExecStart=${FRPS_BINARY} -c ${FRPS_CONFIG_FILE}
Restart=on-failure
RestartSec=5s
LimitNOFILE=1048576

[Install]
WantedBy=multi-user.target
EOF
    systemctl daemon-reload || { LOGE "systemctl daemon-reload 失败"; return 1; }
    systemctl enable "${FRPS_SERVICE_NAME}" || { LOGE "设置 FRPS 开机自启失败"; return 1; }
    LOGI "FRPS 服务配置完成"
}

# 配置 FRPS 配置文件 (适配上游 v0.52+ / v0.72+ TOML 严格规范)
configure_frps_config() {
    local bind_addr="0.0.0.0" bind_addr_choice=""
    local bind_port="" token="" max_pool_count="10"
    local tls_force=false
    local enable_kcp=false kcp_port=""
    local enable_quic=false quic_port=""
    local enable_vhost=false vhost_http_port="" vhost_https_port=""
    local enable_dashboard=false dash_addr="127.0.0.1" dash_addr_choice="" dash_port="" dash_user="" dash_pass=""
    local tmp_config=""

    LOGI "开始配置 FRPS (${FRPS_CONFIG_FILE})..."
    mkdir -p "${FRPS_CONFIG_DIR}" || return 1
    chmod 750 "${FRPS_CONFIG_DIR}"

    echo -e "\n${blue}=== 步骤 1/4: 基础监听与认证 ===${plain}"
    echo -e "请选择监听地址:"
    echo -e "  ${green}1.${plain} 0.0.0.0 (IPv4 全部网卡) [默认]"
    echo -e "  ${green}2.${plain} :: (IPv4/IPv6 双栈全部网卡)"
    read -r -p "请输入选择 [1-2, 默认 1]: " bind_addr_choice || return 1
    case "$(trim_whitespace "${bind_addr_choice}")" in
        ""|1) bind_addr="0.0.0.0" ;;
        2) bind_addr="::" ;;
        *)
            LOGW "无效选择，默认使用 0.0.0.0"
            bind_addr="0.0.0.0"
            ;;
    esac

    read_port "请输入服务端监听端口 (bindPort)" bind_port "监听端口" "7000" || return 1

    read -r -p "请输入连接认证 token (留空自动生成随机强令牌): " token || return 1
    token="$(trim_whitespace "${token}")"
    if [[ -z "${token}" ]]; then
        token="$(generate_token)"
        LOGI "已自动生成随机 token: ${token}"
    fi

    echo -e "\n${blue}=== 步骤 2/4: 传输与多协议选项 ===${plain}"
    read_positive_int "请输入单代理最大连接池数量 (transport.maxPoolCount)" max_pool_count "maxPoolCount" "10" "1000" || return 1

    if confirm "是否强制客户端使用 TLS 加密连接 (transport.tls.force)?" "n"; then
        tls_force=true
    fi

    if confirm "是否启用 KCP 协议监听 (UDP)?" "n"; then
        enable_kcp=true
        read_port "请输入 KCP 监听端口 (kcpBindPort)" kcp_port "KCP 端口" "${bind_port}" || return 1
    fi

    if confirm "是否启用 QUIC 协议监听 (UDP)?" "n"; then
        enable_quic=true
        while true; do
            read_port "请输入 QUIC 监听端口 (quicBindPort)" quic_port "QUIC 端口" "7002" || return 1
            if [[ "${enable_kcp}" == true && "${quic_port}" == "${kcp_port}" ]]; then
                LOGE "QUIC 端口与 KCP 端口均为 UDP，不能相同 (${kcp_port})，请重新输入"
                continue
            fi
            break
        done
    fi

    echo -e "\n${blue}=== 步骤 3/4: HTTP/HTTPS 虚拟主机 (可选) ===${plain}"
    if confirm "是否启用 HTTP/HTTPS 虚拟主机代理端口?" "n"; then
        enable_vhost=true
        read_port "请输入 HTTP 虚拟主机端口 (vhostHTTPPort)" vhost_http_port "vhostHTTPPort" "80" || return 1
        while true; do
            read_port "请输入 HTTPS 虚拟主机端口 (vhostHTTPSPort)" vhost_https_port "vhostHTTPSPort" "443" || return 1
            if [[ "${vhost_https_port}" == "${vhost_http_port}" ]]; then
                LOGE "HTTPS 虚拟主机端口不能与 HTTP 端口相同 (${vhost_http_port})，请重新输入"
                continue
            fi
            break
        done
    fi

    echo -e "\n${blue}=== 步骤 4/4: Web 管理面板 Dashboard (可选) ===${plain}"
    if confirm "是否启用 Web 管理面板 (webServer)?" "n"; then
        enable_dashboard=true
        echo -e "请选择面板监听地址:"
        echo -e "  ${green}1.${plain} 127.0.0.1 (仅本机/反代访问，推荐) [默认]"
        echo -e "  ${green}2.${plain} 0.0.0.0 (公网监听)"
        read -r -p "请输入选择 [1-2, 默认 1]: " dash_addr_choice || return 1
        case "$(trim_whitespace "${dash_addr_choice}")" in
            ""|1) dash_addr="127.0.0.1" ;;
            2) dash_addr="0.0.0.0" ;;
            *)
                LOGW "无效选择，默认使用 127.0.0.1"
                dash_addr="127.0.0.1"
                ;;
        esac
        read_port "请输入面板端口 (webServer.port)" dash_port "面板端口" "7500" || return 1
        read -r -p "请输入面板用户名 (webServer.user) [默认 admin]: " dash_user || return 1
        dash_user="$(trim_whitespace "${dash_user}")"
        [[ -z "${dash_user}" ]] && dash_user="admin"

        read -r -p "请输入面板密码 (webServer.password, 留空自动生成): " dash_pass || return 1
        dash_pass="$(trim_whitespace "${dash_pass}")"
        if [[ -z "${dash_pass}" ]]; then
            dash_pass="$(generate_token)"
            LOGI "已自动生成面板密码: ${dash_pass}"
        fi
    fi

    tmp_config="$(mktemp "${FRPS_CONFIG_DIR}/frps.toml.tmp.XXXXXX")" || return 1
    chmod 600 "${tmp_config}"

    {
        printf 'bindAddr = "%s"\n' "$(toml_escape "${bind_addr}")"
        printf 'bindPort = %d\n' "${bind_port}"
        if [[ "${enable_kcp}" == true ]]; then
            printf 'kcpBindPort = %d\n' "${kcp_port}"
        fi
        if [[ "${enable_quic}" == true ]]; then
            printf 'quicBindPort = %d\n' "${quic_port}"
        fi
        if [[ "${enable_vhost}" == true ]]; then
            printf 'vhostHTTPPort = %d\n' "${vhost_http_port}"
            printf 'vhostHTTPSPort = %d\n' "${vhost_https_port}"
        fi

        printf '\n[auth]\n'
        printf 'method = "token"\n'
        printf 'token = "%s"\n' "$(toml_escape "${token}")"

        printf '\n[transport]\n'
        printf 'tcpMux = true\n'
        printf 'maxPoolCount = %d\n' "${max_pool_count}"
        if [[ "${tls_force}" == true ]]; then
            printf '\n[transport.tls]\n'
            printf 'force = true\n'
        fi

        if [[ "${enable_dashboard}" == true ]]; then
            printf '\n[webServer]\n'
            printf 'addr = "%s"\n' "$(toml_escape "${dash_addr}")"
            printf 'port = %d\n' "${dash_port}"
            printf 'user = "%s"\n' "$(toml_escape "${dash_user}")"
            printf 'password = "%s"\n' "$(toml_escape "${dash_pass}")"
        fi
    } >"${tmp_config}"

    if [[ -x "${FRPS_BINARY}" ]]; then
        if ! validate_frps_config "${tmp_config}"; then
            rm -f "${tmp_config}"
            LOGW "新配置未生效，保留原有配置"
            return 1
        fi
    fi

    if ! mv -f "${tmp_config}" "${FRPS_CONFIG_FILE}"; then
        rm -f "${tmp_config}"
        LOGE "写入配置文件失败: ${FRPS_CONFIG_FILE}"
        return 1
    fi
    chmod 600 "${FRPS_CONFIG_FILE}"

    echo ""
    LOGI "FRPS 配置文件已生成: ${FRPS_CONFIG_FILE} (权限 600)"
    echo_info "监听地址" "${bind_addr}:${bind_port}"
    echo_info "认证 Token" "${token}"
    if [[ "${enable_kcp}" == true ]]; then
        echo_info "KCP 端口" "${kcp_port}/udp"
    fi
    if [[ "${enable_quic}" == true ]]; then
        echo_info "QUIC 端口" "${quic_port}/udp"
    fi
    if [[ "${enable_vhost}" == true ]]; then
        echo_info "VHost 端口" "HTTP=${vhost_http_port}, HTTPS=${vhost_https_port}"
    fi
    if [[ "${enable_dashboard}" == true ]]; then
        echo_info "管理面板" "http://${dash_addr}:${dash_port} (用户: ${dash_user})"
    fi
    return 0
}

# 启动 FRPS
start_frps() {
    if [[ ! -f "${FRPS_SERVICE_FILE}" ]]; then
        LOGE "FRPS 尚未安装，请先执行安装"
        return 1
    fi
    validate_frps_config || return 1
    LOGI "正在启动 FRPS..."
    if ! systemctl start "${FRPS_SERVICE_NAME}"; then
        LOGE "启动 FRPS 失败，请查看日志排查 (journalctl -u ${FRPS_SERVICE_NAME} -n 50 --no-pager)"
        return 1
    fi
    if systemctl is-active --quiet "${FRPS_SERVICE_NAME}"; then
        LOGI "FRPS 启动成功"
        return 0
    fi
    LOGE "FRPS 启动后未能保持运行，请检查日志"
    return 1
}

# 重启 FRPS
restart_frps() {
    if [[ ! -f "${FRPS_SERVICE_FILE}" ]]; then
        LOGE "FRPS 尚未安装，请先执行安装"
        return 1
    fi
    validate_frps_config || return 1
    LOGI "正在重启 FRPS..."
    if ! systemctl restart "${FRPS_SERVICE_NAME}"; then
        LOGE "重启 FRPS 失败，请查看日志排查"
        return 1
    fi
    if systemctl is-active --quiet "${FRPS_SERVICE_NAME}"; then
        LOGI "FRPS 重启成功"
        return 0
    fi
    LOGE "FRPS 重启后未能保持运行，请检查日志"
    return 1
}

# 停止 FRPS
stop_frps() {
    if [[ ! -f "${FRPS_SERVICE_FILE}" ]]; then
        LOGE "FRPS 尚未安装"
        return 1
    fi
    LOGI "正在停止 FRPS..."
    if systemctl stop "${FRPS_SERVICE_NAME}"; then
        LOGI "FRPS 已停止"
        return 0
    fi
    LOGE "停止 FRPS 失败"
    return 1
}

# 安装 FRPS
install_frps() {
    LOGI "开始安装 FRPS..."
    if [[ -f "${FRPS_SERVICE_FILE}" || -f "${FRPS_BINARY}" ]]; then
        LOGE "检测到系统已安装 FRPS，请使用更新功能或先卸载后再安装"
        return 1
    fi

    check_systemd || return 1
    check_dependencies || return 1
    get_arch || return 1

    if [[ -z "${GITHUB_PROXY}" ]]; then
        configure_github_proxy || return 1
    fi

    clear_version_cache
    if ! ensure_latest_version; then
        LOGE "获取 FRPS 最新版本失败，请检查网络连接或配置 GitHub 加速代理"
        return 1
    fi

    mkdir -p "${FRPS_CONFIG_DIR}" || return 1
    chmod 750 "${FRPS_CONFIG_DIR}"

    install_frps_binary "${_CACHED_LATEST_TAG}" || return 1
    configure_frps_config || return 1
    configure_frps_service || return 1
    start_frps || return 1

    LOGI "FRPS (${_CACHED_LATEST_TAG}) 安装完成并已启动！"
}

# 更新 FRPS
update_frps() {
    local current_version="" latest_tag="" latest_num="" was_active=false

    LOGI "开始检查 FRPS 更新..."
    if [[ ! -f "${FRPS_BINARY}" && ! -f "${FRPS_SERVICE_FILE}" ]]; then
        LOGE "当前系统未安装 FRPS，请先执行安装"
        return 1
    fi

    check_systemd || return 1
    check_dependencies || return 1
    get_arch || return 1

    current_version="$(get_installed_version)"
    if [[ -n "${current_version}" ]]; then
        LOGI "当前版本: v${current_version}"
    else
        LOGW "无法获取当前安装版本，将尝试更新至最新版本"
    fi

    if [[ -z "${GITHUB_PROXY}" ]]; then
        configure_github_proxy || return 1
    fi

    clear_version_cache
    if ! ensure_latest_version; then
        LOGE "获取 FRPS 最新版本失败，请检查网络连接或配置 GitHub 加速代理"
        return 1
    fi
    latest_tag="${_CACHED_LATEST_TAG}"
    latest_num="${latest_tag#v}"

    if [[ -n "${current_version}" && "${current_version}" == "${latest_num}" ]]; then
        LOGI "当前已是最新版本 (${latest_tag})，无需更新"
        return 0
    fi

    LOGI "最新版本: ${latest_tag}"
    if ! confirm "确认将 FRPS 更新至 ${latest_tag}?" "y"; then
        LOGI "已取消更新"
        return 0
    fi

    if systemctl is-active --quiet "${FRPS_SERVICE_NAME}" 2>/dev/null; then
        was_active=true
    fi

    install_frps_binary "${latest_tag}" || return 1

    if [[ ! -f "${FRPS_SERVICE_FILE}" ]] || ! grep -q '^Restart=' "${FRPS_SERVICE_FILE}" 2>/dev/null || ! grep -q '^LimitNOFILE=' "${FRPS_SERVICE_FILE}" 2>/dev/null; then
        if confirm "检测到 systemd 服务配置较旧或缺失，是否同步更新为推荐规范 (含 Restart/LimitNOFILE)?" "y"; then
            configure_frps_service || return 1
        fi
    fi

    if [[ -f "${FRPS_CONFIG_FILE}" ]]; then
        if ! validate_frps_config "${FRPS_CONFIG_FILE}"; then
            LOGW "新版本校验现有配置失败，请检查 ${FRPS_CONFIG_FILE} 是否有不兼容的配置项后再手动重启"
            return 1
        fi
    fi

    if [[ "${was_active}" == true ]]; then
        restart_frps || return 1
        LOGI "FRPS 已更新至 ${latest_tag} 并重启完成 (建议随后同步更新 frpc 客户端)"
    else
        LOGI "FRPS 已更新至 ${latest_tag} (服务当前处于未运行状态)"
    fi
}

# 重新生成 FRPS 配置
reconfigure_frps() {
    local backup=""
    if [[ ! -f "${FRPS_BINARY}" ]]; then
        LOGE "当前系统未安装 FRPS，请先执行安装"
        return 1
    fi
    if [[ -f "${FRPS_CONFIG_FILE}" ]]; then
        backup="$(mktemp)" || return 1
        cp -p "${FRPS_CONFIG_FILE}" "${backup}" || { rm -f "${backup}"; return 1; }
    fi
    if ! configure_frps_config; then
        [[ -n "${backup}" ]] && rm -f "${backup}"
        return 1
    fi
    if systemctl is-active --quiet "${FRPS_SERVICE_NAME}" 2>/dev/null; then
        if ! restart_frps; then
            if [[ -n "${backup}" && -f "${backup}" ]]; then
                LOGW "新配置重启失败，正在恢复原有配置并尝试重启..."
                mv -f "${backup}" "${FRPS_CONFIG_FILE}"
                chmod 600 "${FRPS_CONFIG_FILE}"
                systemctl restart "${FRPS_SERVICE_NAME}" >/dev/null 2>&1 || true
            fi
            return 1
        fi
    else
        LOGI "配置已更新，服务当前未运行"
    fi
    [[ -n "${backup}" ]] && rm -f "${backup}"
}

# 手动编辑 FRPS 配置
edit_frps_config() {
    local editor="" backup=""
    if [[ ! -f "${FRPS_CONFIG_FILE}" ]]; then
        LOGE "未找到配置文件: ${FRPS_CONFIG_FILE}"
        return 1
    fi

    if [[ -n "${EDITOR:-}" ]] && command -v "${EDITOR}" >/dev/null 2>&1; then
        editor="${EDITOR}"
    elif command -v nano >/dev/null 2>&1; then
        editor="nano"
    elif command -v vim >/dev/null 2>&1; then
        editor="vim"
    elif command -v vi >/dev/null 2>&1; then
        editor="vi"
    else
        LOGE "未找到可用的文本编辑器 (nano/vim/vi)"
        return 1
    fi

    backup="$(mktemp)" || return 1
    cp -p "${FRPS_CONFIG_FILE}" "${backup}" || { rm -f "${backup}"; return 1; }

    while true; do
        "${editor}" "${FRPS_CONFIG_FILE}"
        chmod 600 "${FRPS_CONFIG_FILE}"
        if [[ ! -x "${FRPS_BINARY}" ]] || validate_frps_config "${FRPS_CONFIG_FILE}"; then
            break
        fi
        LOGW "配置文件校验未通过！"
        if confirm "是否重新编辑配置文件?" "y"; then
            continue
        fi
        mv -f "${backup}" "${FRPS_CONFIG_FILE}"
        chmod 600 "${FRPS_CONFIG_FILE}"
        LOGI "已恢复修改前的配置文件"
        return 1
    done

    if cmp -s "${backup}" "${FRPS_CONFIG_FILE}" 2>/dev/null; then
        rm -f "${backup}"
        LOGI "配置文件未发生变化"
        return 0
    fi
    rm -f "${backup}"

    if systemctl is-active --quiet "${FRPS_SERVICE_NAME}" 2>/dev/null; then
        if confirm "配置已修改且校验通过，是否立即重启 FRPS 使配置生效?" "y"; then
            restart_frps
        fi
    else
        LOGI "配置已保存且校验通过"
    fi
}

# 查看 FRPS 配置
show_frps_config() {
    if [[ ! -f "${FRPS_CONFIG_FILE}" ]]; then
        LOGE "未找到配置文件: ${FRPS_CONFIG_FILE}"
        return 1
    fi
    echo -e "${blue}=== ${FRPS_CONFIG_FILE} ===${plain}"
    cat "${FRPS_CONFIG_FILE}"
    echo -e "${blue}=========================${plain}"
}

# 卸载 FRPS
uninstall_frps() {
    if [[ ! -f "${FRPS_BINARY}" && ! -f "${FRPS_SERVICE_FILE}" && ! -d "${FRPS_CONFIG_DIR}" ]]; then
        LOGW "当前系统未安装 FRPS"
        return 0
    fi

    if ! confirm "确认卸载 FRPS？此操作将停止服务并删除二进制文件、systemd 服务及配置文件 (${FRPS_CONFIG_DIR})" "n"; then
        LOGI "已取消卸载"
        return 0
    fi

    LOGI "正在卸载 FRPS..."
    systemctl stop "${FRPS_SERVICE_NAME}" >/dev/null 2>&1 || true
    systemctl disable "${FRPS_SERVICE_NAME}" >/dev/null 2>&1 || true
    rm -f "${FRPS_SERVICE_FILE}" "${FRPS_BINARY}" "${FRPS_BINARY}.new"
    rm -rf "${FRPS_CONFIG_DIR}"
    if command -v systemctl >/dev/null 2>&1; then
        systemctl daemon-reload >/dev/null 2>&1 || true
        systemctl reset-failed "${FRPS_SERVICE_NAME}" >/dev/null 2>&1 || true
    fi
    LOGI "FRPS 卸载完成"
}

# 显示菜单
show_menu() {
    local num=""
    while true; do
        echo -e "
${green}FRPS 管理脚本${plain}
————————————————
${green}0.${plain} 退出脚本
————————————————
${green}1.${plain} 安装 FRPS
${green}2.${plain} 更新 FRPS
${green}3.${plain} 重启 FRPS
${green}4.${plain} 启动 / 停止 FRPS
————————————————
${green}5.${plain} 重新生成 FRPS 配置
${green}6.${plain} 手动修改 FRPS 配置
${green}7.${plain} 查看 FRPS 配置
————————————————
${green}8.${plain} 查看 FRPS 运行状态
${green}9.${plain} 查看 FRPS 日志
${green}10.${plain} 查看 FRPS 报错日志
————————————————
${green}11.${plain} 设置 GitHub 加速代理
${green}12.${plain} 卸载 FRPS
"
        show_frps_status
        echo ""
        if ! read -r -p "请输入选择 [0-12]: " num; then
            echo ""
            exit 0
        fi
        case "$(trim_whitespace "${num}")" in
            0) exit 0 ;;
            1) install_frps ;;
            2) update_frps ;;
            3) restart_frps ;;
            4)
                if systemctl is-active --quiet "${FRPS_SERVICE_NAME}" 2>/dev/null; then
                    stop_frps
                else
                    start_frps
                fi
                ;;
            5) reconfigure_frps ;;
            6) edit_frps_config ;;
            7) show_frps_config ;;
            8) systemctl status "${FRPS_SERVICE_NAME}" --no-pager || true ;;
            9) journalctl -u "${FRPS_SERVICE_NAME}" -n 50 --no-pager || true ;;
            10) journalctl -u "${FRPS_SERVICE_NAME}" -p err -n 50 --no-pager || true ;;
            11) configure_github_proxy ;;
            12) uninstall_frps ;;
            *) LOGE "请输入正确的选项 [0-12]" ;;
        esac
    done
}

# 主函数
main() {
    parse_args "$@"
    check_root
    if [[ -n "${GITHUB_PROXY}" ]]; then
        LOGI "已启用 GitHub 加速代理: ${GITHUB_PROXY}"
    fi
    show_menu
}

if [[ -z "${BASH_SOURCE[0]:-}" || "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi
