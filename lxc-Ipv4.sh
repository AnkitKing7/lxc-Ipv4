#!/bin/bash

# --- Script Title and Branding ---
echo "#####################################################"
echo "#                                                   #"
echo "#   LXD Container Management & IP Forwarding Setup  #"
echo "#   Version 1.0 (2023-10-27)                        #"
echo "#   Made by PowerDev                           #"
echo "#                                                   #"
echo "#####################################################"
echo ""

# --- Configuration ---
DETAILS_FILE="lxd_container_details.txt" # File to save all container and network details

# --- Functions ---

# Function to get default network interface
get_main_interface() {
    ip -4 route show default | grep -oP "dev \K\S+" | head -n 1
}

# Function to get host public IPv4 address
get_public_ipv4() {
    curl -s4 ifconfig.me || curl -s4 ipecho.net/plain || hostname -I | awk '{print $1}'
}

# Function to check if a port is valid
is_valid_port() {
    [[ "$1" =~ ^[0-9]+$ ]] && (( "$1" >= 1 && "$1" <= 65535 )) && return 0
    return 1
}

# Function to generate a random password
generate_password() {
    < /dev/urandom tr -dc A-Za-z0-9_ | head -c16
}

# --- Pre-Checks ---

# Check for root
if [[ $EUID -ne 0 ]]; then
   echo "Error: This script must be run as root. Please use 'sudo bash $0'" 1>&2
   exit 1
fi

# Check for necessary commands
REQUIRED_CMDS="lxc iptables curl ip awk sed tee dpkg sysctl"
for cmd in $REQUIRED_CMDS; do
    if ! command -v "$cmd" &> /dev/null; then
        echo "Error: Required command '$cmd' not found. Please install it."
        echo "For 'lxc' commands, ensure 'lxd' or 'snap install lxd' is installed and initialized."
        echo "For 'iptables', ensure 'iptables' and 'netfilter-persistent' are installed."
        echo "For 'curl', install 'curl'."
        exit 1
    fi
done

# Check if LXD is initialized
if ! lxc profile list &> /dev/null; then
    echo "Error: LXD doesn't seem to be initialized or lxcl doesn't have permissions."
    echo "Please run 'lxd init' and follow the instructions, then try again."
    echo "(You might need 'sudo usermod -a -G lxd $USER' and then log out and in again to get permissions)."
    exit 1
fi

echo ""

# --- Main Script Logic ---

# 1. Automatic Detection of Host Information
echo "1. Detecting Host System Information..."

HOST_PUBLIC_IP=$(get_public_ipv4)
if [ -z "$HOST_PUBLIC_IP" ]; then
    echo "   Warning: Could not automatically detect host public IPv4 address."
    read -p "   Please manually enter your host VPS's public IPv4: " HOST_PUBLIC_IP
    if [ -z "$HOST_PUBLIC_IP" ]; then
        echo "   Error: Public IPv4 cannot be empty. Exiting."
        exit 1
    fi
fi
echo "   Detected Host Public IPv4: $HOST_PUBLIC_IP"

MAIN_NETWORK_INTERFACE=$(get_main_interface)
if [ -z "$MAIN_NETWORK_INTERFACE" ]; then
    echo "   Warning: Could not automatically detect main network interface."
    read -p "   Please manually enter your main network interface (e.g., eth0, ens3): " MAIN_NETWORK_INTERFACE
    if [ -z "$MAIN_NETWORK_INTERFACE" ]; then
        echo "   Error: Main network interface cannot be empty. Exiting."
        exit 1
    fi
else
    read -p "   Detected Main Network Interface: $MAIN_NETWORK_INTERFACE. Is this correct? (y/n) [y]: " confirm_interface
    confirm_interface=${confirm_interface,,}
    if [[ "$confirm_interface" == "n" || "$confirm_interface" == "no" ]]; then
        read -p "   Please enter the correct main network interface: " MAIN_NETWORK_INTERFACE
        if [ -z "$MAIN_NETWORK_INTERFACE" ]; then
            echo "   Error: Main network interface cannot be empty. Exiting."
            exit 1
        fi
    fi
fi
echo "   Using Main Network Interface: $MAIN_NETWORK_INTERFACE"
echo ""

# 2. Configure default LXD profile for SSH Key injection
echo "2. Configuring default LXD profile for SSH Key Injection..."
SSH_KEY_FILE="$HOME/.ssh/id_rsa.pub"
SSH_KEY=""

if [ -f "$SSH_KEY_FILE" ]; then
    read -p "   Found SSH public key at $SSH_KEY_FILE. Inject this key into new containers? (y/n) [y]: " confirm_key_inject
    confirm_key_inject=${confirm_key_inject,,}
    if [[ "$confirm_key_inject" == "y" || "$confirm_key_inject" == "" ]]; then
        SSH_KEY=$(cat "$SSH_KEY_FILE")
    fi
fi

if [ -z "$SSH_KEY" ]; then
    echo "   No SSH key found or chosen for injection."
    echo "   You will need to use 'lxc exec <container> -- bash' to set user passwords after creation."
    read -p "   Do you want to generate a new SSH keypair now? (y/n) [n]: " generate_new_key
    generate_new_key=${generate_new_key,,}
    if [[ "$generate_new_key" == "y" ]]; then
        ssh-keygen -t rsa -b 4096 -f "$HOME/.ssh/id_rsa_lxd" -N ""
        SSH_KEY_FILE="$HOME/.ssh/id_rsa_lxd.pub"
        SSH_KEY=$(cat "$SSH_KEY_FILE")
        echo "   New SSH key generated and will be injected: $SSH_KEY_FILE"
    fi
fi

# Set cloud-init user-data in default profile if SSH_KEY is available
if [ -n "$SSH_KEY" ]; then
    lxc profile set default user.user-data - <<EOF
#cloud-config
users:
- name: ubuntu
  ssh_authorized_keys:
    - $SSH_KEY
# If you want to create another user with sudo access:
#- name: powerdevuser
#  passwd: $(generate_password) # Random password, but best to use SSH key
#  ssh_authorized_keys:
#    - $SSH_KEY
#  groups: sudo
#  shell: /bin/bash
EOF
    echo "   Default LXD profile updated with SSH key for 'ubuntu' user."
else
    echo "   No SSH key set for injection into containers at this time."
fi
echo ""

# Clear previous DETAILS_FILE content and add header
> "$DETAILS_FILE"
echo "#########################################################" >> "$DETAILS_FILE"
echo "LXD Container Details & Port Forwarding Summary by PowerDev-AI" >> "$DETAILS_FILE"
echo "Generated On: $(date)" >> "$DETAILS_FILE"
echo "Host Public IP: $HOST_PUBLIC_IP" >> "$DETAILS_FILE"
echo "Host Interface: $MAIN_NETWORK_INTERFACE" >> "$DETAILS_FILE"
echo "#########################################################" >> "$DETAILS_FILE"
echo "" >> "$DETAILS_FILE"

# 3. Create and Launch LXD Containers
echo "3. Creating and Launching LXD Containers..."
ALL_RUNNING_CONTAINERS=""

while true; do
    read -p "   Enter container name to launch (or 'done' to finish launching): " CONTAINER_NAME
    CONTAINER_NAME=${CONTAINER_NAME,,} # Convert to lowercase for consistency

    if [[ "$CONTAINER_NAME" == "done" ]]; then
        break
    fi

    if lxc info "$CONTAINER_NAME" &> /dev/null; then
        echo "   Error: Container '$CONTAINER_NAME' already exists. Please choose a different name."
        continue
    fi

    read -p "   Enter OS image for '$CONTAINER_NAME' (e.g., ubuntu:22.04, images:debian/11) [ubuntu:22.04]: " OS_IMAGE
    if [ -z "$OS_IMAGE" ]; then
        OS_IMAGE="ubuntu:22.04"
    fi

    echo "   Launching container '$CONTAINER_NAME' with image '$OS_IMAGE'..."
    lxc launch "$OS_IMAGE" "$CONTAINER_NAME"
    if [ $? -ne 0 ]; then
        echo "   Error launching container '$CONTAINER_NAME'. Please check image name or LXD status. Skipping."
        continue
    fi
    echo "   Container '$CONTAINER_NAME' launched successfully."
    ALL_RUNNING_CONTAINERS+="$CONTAINER_NAME "
    
    # Wait for IP address
    TIMEOUT=60
    ELAPSED=0
    CONTAINER_IP=""
    while [ -z "$CONTAINER_IP" ] && [ "$ELAPSED" -lt "$TIMEOUT" ]; do
        sleep 5
        CONTAINER_IP=$(lxc list "$CONTAINER_NAME" -c 4 --format csv | awk '{print $1}')
        ELAPSED=$((ELAPSED + 5))
    done

    if [ -z "$CONTAINER_IP" ]; then
        echo "   Warning: Could not get IP for container '$CONTAINER_NAME' within $TIMEOUT seconds."
        echo "   You might need to restart it or manually check network."
        echo "Container: $CONTAINER_NAME" >> "$DETAILS_FILE"
        echo "  Image: $OS_IMAGE" >> "$DETAILS_FILE"
        echo "  Private IP: Failed to obtain" >> "$DETAILS_FILE"
        echo "" >> "$DETAILS_FILE"
    else
        echo "   Container '$CONTAINER_NAME' Private IP: $CONTAINER_IP"
        echo "Container: $CONTAINER_NAME" >> "$DETAILS_FILE"
        echo "  Image: $OS_IMAGE" >> "$DETAILS_FILE"
        echo "  Private IP: $CONTAINER_IP" >> "$DETAILS_FILE"
        echo "" >> "$DETAILS_FILE"
        echo "   Note: 'ubuntu' user is created. If SSH key was injected, use 'ssh ubuntu@$CONTAINER_IP'."
        echo "   Otherwise, use 'lxc exec $CONTAINER_NAME -- bash' to set password for 'ubuntu' user or install SSH server."
    fi

done
echo ""

# 4. Enable IP Forwarding and NAT (Masquerading)
echo "4. Enabling IP Forwarding and NAT (Masquerading)..."

# Enable IP Forwarding
echo "1" | tee /proc/sys/net/ipv4/ip_forward > /dev/null
if ! grep -q "^net.ipv4.ip_forward=1" /etc/sysctl.conf; then
    echo "net.ipv4.ip_forward=1" | tee -a /etc/sysctl.conf > /dev/null
fi
sysctl -p > /dev/null
echo "   IP Forwarding enabled."

# Ensure netfilter-persistent is installed
if ! dpkg -s netfilter-persistent &> /dev/null; then
    echo "   netfilter-persistent not found. Installing..."
    export DEBIAN_FRONTEND=noninteractive
    apt update -y && apt install -y netfilter-persistent
    unset DEBIAN_FRONTEND
    echo "   netfilter-persistent installed."
else
    echo "   netfilter-persistent is already installed."
fi

# Add NAT (Masquerading) Rule
if ! iptables -t nat -C POSTROUTING -o "$MAIN_NETWORK_INTERFACE" -j MASQUERADE &> /dev/null; then
    iptables -t nat -A POSTROUTING -o "$MAIN_NETWORK_INTERFACE" -j MASQUERADE
    echo "   NAT (Masquerading) rule added for interface $MAIN_NETWORK_INTERFACE."
else
    echo "   NAT (Masquerading) rule already exists for interface $MAIN_NETWORK_INTERFACE."
fi
echo ""

# 5. Set Up Port Forwarding Rules for Containers
echo "5. Setting up Port Forwarding Rules for Launched Containers..."
if [ -z "$ALL_RUNNING_CONTAINERS" ]; then
    echo "   No containers were launched. Skipping port forwarding setup."
else
    echo "Port Forwarding Rules (Host -> Containers):" >> "$DETAILS_FILE"
    for CONTAINER_NAME in $ALL_RUNNING_CONTAINERS; do
        CONTAINER_IP=$(lxc list "$CONTAINER_NAME" -c 4 --format csv | awk '{print $1}' | head -n 1) # Get the first IP if multiple
        if [ -z "$CONTAINER_IP" ]; then
            echo "   Cannot get IP for '$CONTAINER_NAME'. Skipping port forwarding for it."
            continue
        fi

        echo ""
        echo "--- Port Forwarding for Container: $CONTAINER_NAME (IP: $CONTAINER_IP) ---"

        while true; do
            read -p "   Add a port forwarding rule for this container? (y/n/skip-all) [y]: " add_rule
            add_rule=${add_rule,,}

            if [[ "$add_rule" == "n" || "$add_rule" == "no" ]]; then
                echo "   No more rules for '$CONTAINER_NAME'."
                break
            elif [[ "$add_rule" == "skip-all" ]]; then
                echo "   Skipping all remaining containers and port forwarding setup."
                break 2 # Break both loops
            elif [[ "$add_rule" == "y" || "$add_rule" == "" || "$add_rule" == "yes" ]]; then
                
                PUBLIC_PORT=""
                while true; do
                    read -p "      Enter external PUBLIC port on host (e.g., 80, 2222): " PUBLIC_PORT
                    if is_valid_port "$PUBLIC_PORT"; then
                        # Check if the public port is already in use
                        IN_USE=$(iptables -t nat -L PREROUTING -n | grep "tcp dpt:$PUBLIC_PORT" | wc -l)
                        IN_USE_UDP=$(iptables -t nat -L PREROUTING -n | grep "udp dpt:$PUBLIC_PORT" | wc -l)

                        if [[ "$IN_USE" -gt 0 || "$IN_USE_UDP" -gt 0 ]]; then
                            echo "      Warning: Public port $PUBLIC_PORT is already in use by another forwarding rule. Please choose a different one."
                        else
                            break
                        fi
                    else
                        echo "      Invalid public port. Please enter a number between 1 and 65535."
                    fi
                done

                CONTAINER_PORT=""
                while true; do
                    read -p "      Enter internal CONTAINER port (e.g., 80, 22): " CONTAINER_PORT
                    if is_valid_port "$CONTAINER_PORT"; then
                        break
                    else
                        echo "      Invalid container port. Please enter a number between 1 and 65535."
                    fi
                done

                PROTOCOL=""
                while true; do
                    read -p "      Enter protocol (tcp/udp) [tcp]: " PROTOCOL
                    PROTOCOL=${PROTOCOL,,} # Convert to lowercase
                    if [[ -z "$PROTOCOL" || "$PROTOCOL" == "tcp" ]]; then
                        PROTOCOL="tcp"
                        break
                    elif [[ "$PROTOCOL" == "udp" ]]; then
                        break
                    else
                        echo "      Invalid protocol. Please enter 'tcp' or 'udp'."
                    fi
                done

                echo "      Adding rule: Public ($HOST_PUBLIC_IP:$PUBLIC_PORT/$PROTOCOL) -> Container ($CONTAINER_IP:$CONTAINER_PORT/$PROTOCOL)"

                # Add PREROUTING rule
                iptables -t nat -A PREROUTING -p "$PROTOCOL" --dport "$PUBLIC_PORT" -j DNAT --to-destination "${CONTAINER_IP}:${CONTAINER_PORT}"
                if [ $? -eq 0 ]; then
                    echo "         PREROUTING rule added."
                else
                    echo "         Warning: Failed to add PREROUTING rule."
                fi

                # Add FORWARD rule
                iptables -A FORWARD -p "$PROTOCOL" -d "$CONTAINER_IP" --dport "$CONTAINER_PORT" -j ACCEPT
                if [ $? -eq 0 ]; then
                    echo "         FORWARD rule added."
                else
                    echo "         Warning: Failed to add FORWARD rule."
                fi
                echo "  - $CONTAINER_NAME: Public IP $HOST_PUBLIC_IP:$PUBLIC_PORT ($PROTOCOL) -> $CONTAINER_IP:$CONTAINER_PORT" >> "$DETAILS_FILE"
                echo "      Rule added successfully. Remember to check services inside the container and host VPS provider's firewall."
            fi
        done
    done
fi

echo ""
# 6. Save iptables Rules
echo "6. Saving iptables rules permanently..."
netfilter-persistent save
echo "   iptables rules saved successfully."
echo ""

# --- Script End ---
echo "#####################################################"
echo "#                                                   #"
echo "#   LXD Setup by PowerDev Complete!              #"
echo "#                                                   #"
echo "#####################################################"
echo "Detailed information about containers and rules saved to: $DETAILS_FILE"
echo "Current iptables rules review: 'sudo iptables -L -v -n' and 'sudo iptables -t nat -L -v -n'"
echo "Important: Also configure your Host VPS PROVIDER'S firewall (e.g., AWS Security Groups, DigitalOcean Firewall) to ALLOW traffic on the PUBLIC PORTS you've specified!"
echo "If you injected an SSH key, you can SSH to your containers using: 'ssh ubuntu@<container_private_ip>'"
echo "If you need root shell access to a container: 'lxc exec <container_name> -- bash'"
echo ""
