#!/bin/bash

#############################################
# WireGuard Port Manager - Installation Script
#############################################

set -e

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

print_success() {
    echo -e "${GREEN}[SUCCESS]${NC} $*"
}

print_error() {
    echo -e "${RED}[ERROR]${NC} $*" >&2
}

print_info() {
    echo -e "${BLUE}[INFO]${NC} $*"
}

print_warning() {
    echo -e "${YELLOW}[WARNING]${NC} $*"
}

# Check if running as root
if [[ $EUID -ne 0 ]]; then
    print_error "This installation script must be run as root"
    exit 1
fi

echo -e "${BLUE}"
cat << "EOF"
╔════════════════════════════════════════════════════════════╗
║                                                            ║
║          WireGuard Port Manager - Installation            ║
║                                                            ║
║  Comprehensive port forwarding for WireGuard clients      ║
║                  behind CGNAT                              ║
║                                                            ║
╚════════════════════════════════════════════════════════════╝
EOF
echo -e "${NC}"

# Download the main script
SCRIPT_URL="https://github.com/realgorgan/wg-port-manager/raw/refs/heads/main/wg-port-manager.sh"
TEMP_SCRIPT="/tmp/wg-port-manager.sh"

print_info "Downloading wg-port-manager script..."
if command -v curl &> /dev/null; then
    curl -fsSL "$SCRIPT_URL" -o "$TEMP_SCRIPT"
elif command -v wget &> /dev/null; then
    wget -q "$SCRIPT_URL" -O "$TEMP_SCRIPT"
else
    print_error "Neither curl nor wget found. Please install one of them."
    exit 1
fi

if [[ ! -f "$TEMP_SCRIPT" ]]; then
    print_error "Failed to download wg-port-manager.sh"
    exit 1
fi

chmod +x "$TEMP_SCRIPT"
print_success "Script downloaded successfully"

# Detect WireGuard interface
print_info "Detecting WireGuard configuration..."

WG_INTERFACE=""
if [[ -d /etc/wireguard ]]; then
    WG_CONFIGS=($(ls /etc/wireguard/*.conf 2>/dev/null | xargs -n1 basename | sed 's/.conf//'))

    if [[ ${#WG_CONFIGS[@]} -eq 0 ]]; then
        print_warning "No WireGuard configurations found in /etc/wireguard/"
        read -p "Enter WireGuard interface name (default: wg0): " WG_INTERFACE
        WG_INTERFACE=${WG_INTERFACE:-wg0}
    elif [[ ${#WG_CONFIGS[@]} -eq 1 ]]; then
        WG_INTERFACE=${WG_CONFIGS[0]}
        print_success "Found WireGuard interface: $WG_INTERFACE"
    else
        print_info "Multiple WireGuard interfaces found:"
        select interface in "${WG_CONFIGS[@]}"; do
            WG_INTERFACE=$interface
            break
        done
    fi
else
    print_warning "WireGuard directory not found"
    read -p "Enter WireGuard interface name (default: wg0): " WG_INTERFACE
    WG_INTERFACE=${WG_INTERFACE:-wg0}
fi

# Detect external interface
print_info "Detecting external network interface..."

# Get default route interface
DEFAULT_INTERFACE=$(ip route | grep '^default' | awk '{print $5}' | head -1)

if [[ -n "$DEFAULT_INTERFACE" ]]; then
    print_success "Detected external interface: $DEFAULT_INTERFACE"
    read -p "Is this correct? (Y/n): " -n 1 -r
    echo
    if [[ $REPLY =~ ^[Nn]$ ]]; then
        read -p "Enter external interface name: " EXTERNAL_INTERFACE
    else
        EXTERNAL_INTERFACE=$DEFAULT_INTERFACE
    fi
else
    read -p "Enter external interface name (default: eth0): " EXTERNAL_INTERFACE
    EXTERNAL_INTERFACE=${EXTERNAL_INTERFACE:-eth0}
fi

# Check dependencies
print_info "Checking dependencies..."

MISSING_DEPS=()

if ! command -v iptables &> /dev/null; then
    MISSING_DEPS+=("iptables")
fi

if ! command -v wg &> /dev/null; then
    MISSING_DEPS+=("wireguard-tools")
fi

if ! command -v systemctl &> /dev/null; then
    print_warning "systemd not detected - auto-start on boot will not be available"
fi

if [[ ${#MISSING_DEPS[@]} -gt 0 ]]; then
    print_error "Missing required dependencies: ${MISSING_DEPS[*]}"
    print_info "Installing dependencies..."

    apt-get update
    apt-get install -y "${MISSING_DEPS[@]}"

    print_success "Dependencies installed"
fi

# Install the script
print_info "Installing wg-port-manager..."

INSTALL_DIR="/usr/local/bin"
SCRIPT_PATH="$INSTALL_DIR/wg-port-manager"

# Copy script from temp location
cp "$TEMP_SCRIPT" "$SCRIPT_PATH"
chmod +x "$SCRIPT_PATH"

# Create environment configuration
cat > /etc/default/wg-port-manager << EOF
# WireGuard Port Manager Configuration
WG_INTERFACE=$WG_INTERFACE
EXTERNAL_INTERFACE=$EXTERNAL_INTERFACE
EOF

print_success "Installed to: $SCRIPT_PATH"

# Initialize configuration
print_info "Initializing configuration..."
"$SCRIPT_PATH" restore

# Install systemd service if available
if command -v systemctl &> /dev/null; then
    print_info "Installing systemd service..."
    "$SCRIPT_PATH" install
    print_success "Systemd service installed"
fi

# Enable IP forwarding permanently
print_info "Enabling IP forwarding..."

if ! grep -q "^net.ipv4.ip_forward=1" /etc/sysctl.conf; then
    echo "net.ipv4.ip_forward=1" >> /etc/sysctl.conf
    sysctl -p
    print_success "IP forwarding enabled"
else
    print_info "IP forwarding already enabled"
fi

# Create basic WireGuard forwarding rules if they don't exist
print_info "Setting up base WireGuard forwarding rules..."

# Check and add MASQUERADE rule
if ! iptables -t nat -C POSTROUTING -o "$EXTERNAL_INTERFACE" -j MASQUERADE 2>/dev/null; then
    iptables -t nat -A POSTROUTING -o "$EXTERNAL_INTERFACE" -j MASQUERADE
    print_success "Added MASQUERADE rule"
fi

# Check and add WireGuard FORWARD rules
if ! iptables -C FORWARD -i "$WG_INTERFACE" -o "$EXTERNAL_INTERFACE" -j ACCEPT 2>/dev/null; then
    iptables -A FORWARD -i "$WG_INTERFACE" -o "$EXTERNAL_INTERFACE" -j ACCEPT
    print_success "Added WireGuard outbound FORWARD rule"
fi

if ! iptables -C FORWARD -i "$EXTERNAL_INTERFACE" -o "$WG_INTERFACE" -m state --state RELATED,ESTABLISHED -j ACCEPT 2>/dev/null; then
    iptables -A FORWARD -i "$EXTERNAL_INTERFACE" -o "$WG_INTERFACE" -m state --state RELATED,ESTABLISHED -j ACCEPT
    print_success "Added WireGuard inbound FORWARD rule"
fi

# Save iptables rules using iptables-persistent if available
if command -v netfilter-persistent &> /dev/null; then
    print_info "Saving iptables rules with netfilter-persistent..."
    netfilter-persistent save
elif command -v iptables-save &> /dev/null; then
    print_info "Installing iptables-persistent for rule persistence..."
    echo iptables-persistent iptables-persistent/autosave_v4 boolean true | debconf-set-selections
    echo iptables-persistent iptables-persistent/autosave_v6 boolean true | debconf-set-selections
    apt-get install -y iptables-persistent
    print_success "iptables-persistent installed"
fi

# Create bash completion
print_info "Installing bash completion..."

cat > /etc/bash_completion.d/wg-port-manager << 'EOF'
_wg_port_manager_completions()
{
    local cur prev opts
    COMPREPLY=()
    cur="${COMP_WORDS[COMP_CWORD]}"
    prev="${COMP_WORDS[COMP_CWORD-1]}"
    opts="add remove list status restore flush export install help"

    if [[ ${COMP_CWORD} -eq 1 ]]; then
        COMPREPLY=( $(compgen -W "${opts}" -- ${cur}) )
        return 0
    fi

    case "${prev}" in
        status|remove|delete|rm)
            # Complete with existing port numbers
            local ports=$(awk -F: '{print $1}' /etc/wireguard-port-manager/ports.db 2>/dev/null)
            COMPREPLY=( $(compgen -W "${ports}" -- ${cur}) )
            return 0
            ;;
        add)
            # No completion for port number
            return 0
            ;;
    esac
}

complete -F _wg_port_manager_completions wg-port-manager
EOF

print_success "Bash completion installed"

# Print summary
echo ""
echo -e "${GREEN}╔════════════════════════════════════════════════════════════╗${NC}"
echo -e "${GREEN}║                 Installation Complete!                     ║${NC}"
echo -e "${GREEN}╚════════════════════════════════════════════════════════════╝${NC}"
echo ""
print_info "Configuration:"
echo "  WireGuard Interface:  $WG_INTERFACE"
echo "  External Interface:   $EXTERNAL_INTERFACE"
echo "  Command:              wg-port-manager"
echo ""
print_info "Quick Start:"
echo "  Add port forwarding:   wg-port-manager add 3000 10.7.0.2 3000 tcp 'Web Server'"
echo "  List all rules:        wg-port-manager list"
echo "  Show rule status:      wg-port-manager status 3000"
echo "  Remove port:           wg-port-manager remove 3000"
echo ""
print_info "For detailed help, run: wg-port-manager help"
echo ""

if command -v systemctl &> /dev/null; then
    print_success "Port forwarding rules will be automatically restored on reboot"
fi

print_info "You can now add port forwarding rules for your WireGuard clients!"
echo ""
