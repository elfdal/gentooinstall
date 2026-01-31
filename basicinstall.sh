#!/bin/bash
set -euo pipefail

#How to install:
#Read the whole(!) script to make sure everything is to your liking.
#Use the correct target disk, everything gets erased and encrypted. There are comments
#for making a data partition if you like. Set the other parameters to your liking.
#For sound I use another seperate pipewire script, the same goes for nvidia.
#The goal is to build a minimal system with systemd, a binary kernel und the usage
#of binaries in general, so we don't waste time compiling. There will also be added
#a new user, I do not recommend fiddling around with the user_groups or any useflags 
#before the installation, unless you know what you are doing.
#The script has been tested a lot, to make sure it runs correctly, still it could
#fail. I would recommend to test it in virtualbox or similar. The script might look
#weird, but I had my reasons for that. Have fun!

# =============================================================================
# HARDWARE CONFIGURATION
# =============================================================================

#You can use lsblk to check your drives
TARGET_DISK="/dev/sda"                    # Target disk (will be WIPED!)
                                          # Use /dev/nvme0n1 for NVMe drives
                                          # Use /dev/sda for SATA/VirtualBox

#Actual drivers for nvidia have to be installed seperately, but I will set basic parameters to prepare for it
#In virtualbox, make sure to enable efi in the menu!
GPU_TYPE="virtualbox"                     # Options: nvidia | amd | intel | virtualbox
                                          # nvidia     -> NVIDIA proprietary + modeset
                                          # amd        -> AMDGPU open-source
                                          # intel      -> Intel integrated graphics
                                          # virtualbox -> VirtualBox Guest drivers

#Sound
#I recommend pipewire for sound, I made another script for that

# =============================================================================
# SYSTEM CONFIGURATION
# =============================================================================

HOSTNAME="gen-host"                       # System hostname
TIMEZONE="Europe/Vienna"                  # Timezone
                                          # Examples: Europe/London, Europe/Berlin, Europe/Paris,
                                          # America/New_York, America/Los_Angeles, America/Chicago,
                                          # Asia/Tokyo, Asia/Shanghai, Australia/Sydney

KEYMAP="de"                               # Keyboard layout
                                          # Examples: us, uk, de, fr, es, it, pt, ru, jp, dvorak

LOCALE="de_AT.UTF-8"                      # System locale
                                          # Examples: en_US.UTF-8, en_GB.UTF-8, de_DE.UTF-8,
                                          # fr_FR.UTF-8, es_ES.UTF-8, it_IT.UTF-8, pt_BR.UTF-8,
                                          # ja_JP.UTF-8, zh_CN.UTF-8, ru_RU.UTF-8

# =============================================================================
# SWAP CONFIGURATION
# =============================================================================
#You can choose between a swap file and partition, doesn't make much difference
#For starters we use a partition I guess.
# =============================================================================
# SWAP SIZE RECOMMENDATIONS
# =============================================================================
# Based on Gentoo Handbook guidelines:
#
# RAM Size      | Without Hibernation | With Hibernation
# --------------|---------------------|------------------
# <= 2 GB       | 2 × RAM            | 3 × RAM
# 2-8 GB        | = RAM              | 2 × RAM
# 8-64 GB       | 8-16 GB            | 1.5 × RAM
# >= 64 GB      | min. 8 GB          | Not recommended
#
# Notes:
# - Hibernation requires swap >= RAM to store memory contents
# - Modern systems with plenty of RAM often need minimal swap
# - SSDs make swap access faster than traditional HDDs
SWAP_TYPE="partition"                     # Options: partition | file
SWAP_SIZE="4G"                            # Size: 4G, 8G, 16G, etc.

# =============================================================================
# USER CONFIGURATION
# =============================================================================
#Hint: Password for your encryption will be asked at the beginning of the installation
ROOT_PASSWORD="gentoo"                      # Root password
USER_NAME="user"                        # Normal user account name
USER_PASSWORD="gentoo"                      # User password
USER_GROUPS="users,wheel,video,input,render"  # User group memberships

INSTALL_SUDO=true                         # Install sudo? (true/false)

#########################################
#At this point you are finished with the basic configuration, this will most likely result
#in a functional minimal gentoo installation. Still, read the rest to make sure you like it.
#chmod +x thisscript.sh and ./thisscript.sh and you are good to go.

# =============================================================================
# GPU DRIVER CONFIGURATION (auto-configured based on GPU_TYPE)
# =============================================================================

case "${GPU_TYPE}" in
    nvidia)
        VIDEO_CARDS="nvidia"
        KERNEL_CMDLINE_EXTRA="nvidia-drm.modeset=1"
        ;;
    amd)
        VIDEO_CARDS="amdgpu radeonsi"
        KERNEL_CMDLINE_EXTRA=""
        ;;
    intel)
        VIDEO_CARDS="intel"
        KERNEL_CMDLINE_EXTRA=""
        ;;
    virtualbox)
        VIDEO_CARDS="virtualbox vmware"
        KERNEL_CMDLINE_EXTRA=""
        ;;
    *)
        echo "ERROR: Invalid GPU_TYPE: ${GPU_TYPE}"
        exit 1
        ;;
esac

# =============================================================================
# SWAP TYPE VALIDATION
# =============================================================================

case "${SWAP_TYPE}" in
    partition|file)
        echo "Swap type: ${SWAP_TYPE} (${SWAP_SIZE})"
        ;;
    *)
        echo "ERROR: Invalid SWAP_TYPE: ${SWAP_TYPE} (allowed: partition, file)"
        exit 1
        ;;
esac

# =============================================================================
# PRE-INSTALLATION CHECKS
# =============================================================================

# Check for UEFI firmware
if [ ! -d /sys/firmware/efi ]; then
    echo "ERROR: UEFI firmware not detected! This script requires UEFI."
    exit 1
fi

# Confirm disk wipe
read -p "WARNING: This will ERASE ${TARGET_DISK} completely. Continue? type the letter c : " answer
case "${answer}" in
    [cC])
        echo "Proceeding with installation..."
        ;;
    *)
        echo "Installation aborted."
        exit 1
        ;;
esac

# =============================================================================
# DISK PARTITIONING
# =============================================================================

echo "==> Partitioning ${TARGET_DISK}..."

# Wipe existing partition table
wipefs -a "${TARGET_DISK}" || true

# Create GPT partition table
parted -s "${TARGET_DISK}" mklabel gpt

# Create EFI System Partition (1 GiB)
parted -s "${TARGET_DISK}" unit MiB mkpart ESP fat32 1 1025 set 1 esp on

# Create LUKS partition (remaining space)
parted -s "${TARGET_DISK}" unit MiB mkpart luks 1025 100%

# Wait for kernel to register changes
udevadm settle
sleep 1

# Determine partition naming scheme
PART_ESP="${TARGET_DISK}1"
PART_LUKS="${TARGET_DISK}2"
if [[ "${TARGET_DISK}" =~ "nvme" ]] || [[ "${TARGET_DISK}" =~ "mmcblk" ]]; then
    PART_ESP="${TARGET_DISK}p1"
    PART_LUKS="${TARGET_DISK}p2"
fi

# Format ESP
mkfs.vfat -F 32 -n ESP "${PART_ESP}"

# =============================================================================
# LUKS ENCRYPTION & LVM SETUP
# =============================================================================

echo "==> Setting up LUKS encryption and LVM..."

# Create LUKS2 encrypted container with Argon2id
cryptsetup luksFormat --type luks2 --pbkdf argon2id --force-password "${PART_LUKS}"

# Open the encrypted container
cryptsetup open "${PART_LUKS}" cryptroot

# Initialize LVM physical volume
pvcreate -f /dev/mapper/cryptroot

# Create volume group
vgcreate gentoo /dev/mapper/cryptroot

# Create swap logical volume if partition type is selected
if [ "${SWAP_TYPE}" = "partition" ]; then
    echo "==> Creating swap partition (${SWAP_SIZE})..."
    lvcreate -L "${SWAP_SIZE}" -n swap gentoo
fi

# Optional: Create a separate data partition
# Uncomment the following line to create a data partition (adjust size as needed)
#lvcreate -L 50G -n data gentoo
# You need to uncomment 3(!) other lines to have a data partition (and use the right fstab part)

# Create root logical volume (use all remaining space)
lvcreate -l 100%FREE -n root gentoo

# Wait for device nodes to appear
udevadm settle
sleep 1

# Format and activate swap partition
if [ "${SWAP_TYPE}" = "partition" ]; then
    mkswap -L swap /dev/gentoo/swap
    swapon /dev/gentoo/swap
fi

# Optional: Format the data partition
# Uncomment if you created a data partition above
#mkfs.ext4 -F -L data /dev/gentoo/data

# Format root filesystem
mkfs.ext4 -F -L root /dev/gentoo/root

# =============================================================================
# MOUNTING & STAGE3 DOWNLOAD
# =============================================================================

echo "==> Mounting filesystems and downloading Stage3..."

# Mount root filesystem
mkdir -p /mnt/gentoo
mount /dev/gentoo/root /mnt/gentoo

# Mount ESP
mkdir -p /mnt/gentoo/efi
mount "${PART_ESP}" /mnt/gentoo/efi

# Optional: Create mount point for data partition
# Uncomment if you created a data partition
#mkdir -p /mnt/gentoo/mnt/data

# Download latest Stage3 desktop (systemd) tarball
cd /mnt/gentoo

LATEST_TXT="https://distfiles.gentoo.org/releases/amd64/autobuilds/latest-stage3-amd64-desktop-systemd.txt"
STAGE3_PATH=$(curl -s "${LATEST_TXT}" | grep -v "^#" | grep "stage3-amd64-desktop-systemd" | awk '{print $1}' | head -n1)

echo "Downloading: ${STAGE3_PATH}"
wget -q --show-progress "https://distfiles.gentoo.org/releases/amd64/autobuilds/${STAGE3_PATH}" -O stage3.tar.xz

# Extract Stage3
echo "Extracting Stage3..."
tar xpf stage3.tar.xz --xattrs-include='*.*' --numeric-owner

# =============================================================================
# CHROOT ENVIRONMENT PREPARATION
# =============================================================================

echo "==> Preparing chroot environment..."

# Copy DNS configuration
cp --dereference /etc/resolv.conf /mnt/gentoo/etc/

# Mount necessary filesystems for chroot
mount --types proc /proc /mnt/gentoo/proc
mount --rbind /sys /mnt/gentoo/sys
mount --make-rslave /mnt/gentoo/sys
mount --rbind /dev /mnt/gentoo/dev
mount --make-rslave /mnt/gentoo/dev
mount --bind /run /mnt/gentoo/run
mount --make-slave /mnt/gentoo/run

# Get UUIDs for configuration files
UUID_ESP=$(blkid -s UUID -o value "${PART_ESP}")
UUID_LUKS=$(blkid -s UUID -o value "${PART_LUKS}")

if [ -z "${UUID_LUKS}" ]; then
    echo "ERROR: Could not read LUKS UUID!"
    exit 1
fi

# Create swapfile if file type is selected
if [ "${SWAP_TYPE}" = "file" ]; then
    echo "==> Creating swapfile (${SWAP_SIZE})..."
    
    # Convert size to megabytes (e.g., 4G -> 4096, 512M -> 512)
    SWAP_SIZE_MB=$(echo "${SWAP_SIZE}" | tr '[:lower:]' '[:upper:]' | awk '
        /G$/ { print int($0) * 1024; next }
        /M$/ { print int($0); next }
        { print int($0) }
    ')
    
    dd if=/dev/zero of=/mnt/gentoo/swapfile bs=1M count="${SWAP_SIZE_MB}" status=progress
    chmod 600 /mnt/gentoo/swapfile
    mkswap /mnt/gentoo/swapfile
    swapon /mnt/gentoo/swapfile
    echo "Swapfile created and activated"
fi

# =============================================================================
# FSTAB GENERATION
# =============================================================================

echo "==> Generating /etc/fstab..."

if [ "${SWAP_TYPE}" = "partition" ]; then
    cat > /mnt/gentoo/etc/fstab <<FSTAB
# <device>              <mount>      <type>  <options>             <dump> <pass>
UUID=${UUID_ESP}        /efi         vfat    noatime,umask=0077    0 2
/dev/gentoo/root        /            ext4    defaults,noatime      0 1
/dev/gentoo/swap        none         swap    sw                    0 0

# Optional: Uncomment if you created a data partition
#/dev/gentoo/data       /mnt/data    ext4    defaults,noatime      0 2
FSTAB
else
    cat > /mnt/gentoo/etc/fstab <<FSTAB
# <device>              <mount>      <type>  <options>             <dump> <pass>
UUID=${UUID_ESP}        /efi         vfat    noatime,umask=0077    0 2
/dev/gentoo/root        /            ext4    defaults,noatime      0 1
/swapfile               none         swap    sw                    0 0

# Optional: Uncomment if you created a data partition
#/dev/gentoo/data       /mnt/data    ext4    defaults,noatime      0 2
FSTAB
fi

echo "fstab created for SWAP_TYPE=${SWAP_TYPE}:"
cat /mnt/gentoo/etc/fstab


# =============================================================================
# CPU ARCHITECTURE DETECTION (x86-64-v3)
# =============================================================================


# Default values
BINHOST_ARCH="x86-64"
MARCH_FLAGS="-march=x86-64 -mtune=generic"

# VirtualBox safety check (AVX2 can cause instability in VMs)
if [ "${GPU_TYPE}" = "virtualbox" ]; then
    echo "==> VirtualBox detected: Using standard x86-64 for compatibility"
else
    # Real hardware: Check for full x86-64-v3 support
    echo "==> Checking CPU for x86-64-v3 support..."
    
    REQUIRED_FLAGS="avx avx2 bmi1 bmi2 f16c fma lzcnt movbe"
    CPU_FLAGS=$(grep -m1 "^flags" /proc/cpuinfo)
    V3_SUPPORT=true
    
    for flag in $REQUIRED_FLAGS; do
        if ! echo "$CPU_FLAGS" | grep -qw "$flag"; then
            echo "  Missing flag: $flag"
            V3_SUPPORT=false
            break
        fi
    done
    
    if [ "$V3_SUPPORT" = true ]; then
        echo "  CPU supports x86-64-v3! Using optimized binaries and compiler flags."
        BINHOST_ARCH="x86-64-v3"
        MARCH_FLAGS="-march=x86-64-v3"
    else
        echo "  Standard x86-64 detected"
    fi
fi


echo "==> Configuring binhost for ${BINHOST_ARCH}..."

mkdir -p /mnt/gentoo/etc/portage/binrepos.conf
cat > /mnt/gentoo/etc/portage/binrepos.conf/gentoobinhost.conf <<EOF
[gentoobinhost]
priority = 9999
sync-uri = https://distfiles.gentoo.org/releases/amd64/binpackages/23.0/${BINHOST_ARCH}
location = /var/cache/binhost/gentoo
#verify-signature = true
EOF

# =============================================================================
# INNER SCRIPT GENERATION
# =============================================================================
# This script will be executed inside the chroot environment to complete
# the system configuration. It handles tasks that must run within the new
# system's context (package installation, service configuration, etc.)
# =============================================================================

echo "==> Creating inner installation script..."

cat > /mnt/gentoo/root/install_inner.sh <<'INNEREOF'
#!/bin/bash
set -eo pipefail

# Reload environment
source /etc/profile
env-update

# =============================================================================
# PORTAGE CONFIGURATION (make.conf)
# =============================================================================

cat > /etc/portage/make.conf <<'MAKECONF'
COMMON_FLAGS="-O2 -pipe MARCH_FLAGS_PLACEHOLDER"
CFLAGS="${COMMON_FLAGS}"
CXXFLAGS="${COMMON_FLAGS}"
MAKEOPTS="MAKEOPTS_PLACEHOLDER"
ACCEPT_LICENSE="*"
FEATURES="getbinpkg parallel-install binpkg-request-signature"
MAKECONF

# Add GPU-specific VIDEO_CARDS
echo "VIDEO_CARDS=\"VIDEO_CARDS_PLACEHOLDER\"" >> /etc/portage/make.conf

# Add USE flags for systemd, encryption, desktop features
echo "USE=\"dist-kernel lvm cryptsetup wayland systemd-boot policykit networkmanager libinput\"" >> /etc/portage/make.conf

# =============================================================================
# PORTAGE DIRECTORY STRUCTURE
# =============================================================================

# Create necessary Portage configuration directories
mkdir -p /etc/portage/repos.conf
cp /usr/share/portage/config/repos.conf /etc/portage/repos.conf/gentoo.conf

mkdir -p /etc/portage/package.accept_keywords
mkdir -p /etc/portage/package.use
mkdir -p /etc/portage/package.mask
mkdir -p /etc/portage/package.unmask

# =============================================================================
# SYNC PORTAGE TREE
# =============================================================================

echo "==> Syncing Portage tree..."
emerge-webrsync

# =============================================================================
# BINARY PACKAGE VERIFICATION SETUP
# =============================================================================

echo "==> Setting up binary package verification..."
emerge --quiet app-portage/getuto || true
getuto || true

# =============================================================================
# SYSTEMD-BOOT PACKAGE CONFIGURATION
# =============================================================================

cat > /etc/portage/package.use/systemd-boot <<'PKGUSE'
sys-apps/systemd boot
sys-kernel/installkernel systemd systemd-boot dracut
PKGUSE

# =============================================================================
# TIMEZONE CONFIGURATION
# =============================================================================

ln -sf /usr/share/zoneinfo/TIMEZONE_PLACEHOLDER /etc/localtime

# =============================================================================
# LOCALE CONFIGURATION
# =============================================================================

# Generate selected locale
echo "LOCALE_PLACEHOLDER UTF-8" > /etc/locale.gen

# Add English as fallback if not already selected
if [ "LOCALE_PLACEHOLDER" != "en_US.UTF-8" ]; then
    echo "en_US.UTF-8 UTF-8" >> /etc/locale.gen
fi

locale-gen

# Set system locale
echo "LANG=LOCALE_PLACEHOLDER" > /etc/locale.conf
echo "LC_COLLATE=C.UTF-8" >> /etc/locale.conf

# =============================================================================
# KEYBOARD LAYOUT CONFIGURATION
# =============================================================================

# Console (TTY) keymap
echo "KEYMAP=KEYMAP_PLACEHOLDER" > /etc/vconsole.conf

# X11 keymap (for Xwayland and X11 applications)
mkdir -p /etc/X11/xorg.conf.d
cat > /etc/X11/xorg.conf.d/00-keyboard.conf <<XKBD
Section "InputClass"
    Identifier "system-keyboard"
    MatchIsKeyboard "on"
    Option "XkbLayout" "KEYMAP_PLACEHOLDER"
EndSection
XKBD

# Wayland keymap (environment variable for compositors)
mkdir -p /etc/profile.d
cat > /etc/profile.d/keyboard.sh <<WKBD
export XKB_DEFAULT_LAYOUT="KEYMAP_PLACEHOLDER"
WKBD
chmod +x /etc/profile.d/keyboard.sh

# =============================================================================
# HOSTNAME CONFIGURATION
# =============================================================================

echo "HOSTNAME_PLACEHOLDER" > /etc/hostname

# =============================================================================
# DRACUT CONFIGURATION (for initramfs)
# =============================================================================

mkdir -p /etc/dracut.conf.d
cat > /etc/dracut.conf.d/10-crypt.conf <<'DRACUT'
add_dracutmodules+=" lvm crypt systemd "
hostonly="yes"
DRACUT

# =============================================================================
# KERNEL INSTALLATION CONFIGURATION
# =============================================================================

mkdir -p /etc/installkernel
echo "layout=systemd-boot" > /etc/installkernel/installkernel.conf

# =============================================================================
# INSTALL BASE SYSTEM PACKAGES
# =============================================================================

echo "==> Installing base system packages..."
emerge -g --quiet --noreplace \
    sys-kernel/dracut \
    sys-kernel/installkernel \
    sys-kernel/gentoo-kernel-bin \
    sys-kernel/linux-firmware \
    sys-firmware/intel-microcode \
    sys-fs/cryptsetup \
    sys-fs/lvm2 \
    sys-apps/systemd \
    sys-fs/dosfstools

# =============================================================================
# SYSTEMD SERVICE CONFIGURATION
# =============================================================================

systemctl daemon-reload 2>/dev/null || true
systemctl enable lvm2-monitor

# =============================================================================
# BOOTLOADER INSTALLATION (systemd-boot)
# =============================================================================

bootctl install

# =============================================================================
# KERNEL COMMAND LINE CONFIGURATION
# =============================================================================

mkdir -p /etc/kernel
echo "rd.luks.uuid=UUID_LUKS_PLACEHOLDER rd.lvm.vg=gentoo root=/dev/mapper/gentoo-root rw quiet KERNEL_CMDLINE_EXTRA_PLACEHOLDER" > /etc/kernel/cmdline
#You could remove the variable "quiet" right after "rw" and then the output at boot time is verbose

# =============================================================================
# INITRAMFS GENERATION
# =============================================================================

echo "==> Generating initramfs..."
emerge --config sys-kernel/gentoo-kernel-bin || true

# =============================================================================
# CPU-SPECIFIC OPTIMIZATIONS
# =============================================================================

emerge -q --oneshot app-portage/cpuid2cpuflags
echo "*/* $(cpuid2cpuflags)" > /etc/portage/package.use/00cpu-flags

# =============================================================================
# SUDO INSTALLATION (if enabled)
# =============================================================================

if [ "INSTALL_SUDO_PLACEHOLDER" = "true" ]; then
    echo "==> Installing sudo..."
    emerge -q app-admin/sudo || true
    mkdir -p /etc/sudoers.d
    echo "%wheel ALL=(ALL:ALL) ALL" > /etc/sudoers.d/wheel
    chmod 440 /etc/sudoers.d/wheel
fi

# =============================================================================
# ADDITIONAL USEFUL PACKAGES
# =============================================================================

emerge -q app-portage/eix
emerge -q x11-base/xwayland || true
emerge -q app-portage/gentoolkit
emerge -q app-eselect/eselect-repository

# =============================================================================
# USER ACCOUNT CONFIGURATION
# =============================================================================

# Set root password
echo "root:ROOT_PASSWORD_PLACEHOLDER" | chpasswd

# Create normal user account
if ! id "USER_NAME_PLACEHOLDER" &>/dev/null; then
    useradd -m -G USER_GROUPS_PLACEHOLDER -s /bin/bash "USER_NAME_PLACEHOLDER"
fi

# Set user password
echo "USER_NAME_PLACEHOLDER:USER_PASSWORD_PLACEHOLDER" | chpasswd

# =============================================================================
# GPU DRIVER INSTALLATION
# =============================================================================

case "GPU_TYPE_PLACEHOLDER" in
    nvidia)
        echo "NVIDIA drivers require separate configuration, another script for that"
        ;;
    virtualbox)
        echo "==> VirtualBox: Guest Additions would be installed here..."
        # emerge -q app-emulation/virtualbox-guest-additions || true
        ;;
esac

# =============================================================================
# NETWORK MANAGER SETUP
# =============================================================================

emerge -q net-misc/networkmanager

# Add user to plugdev group for NetworkManager
gpasswd -a USER_NAME_PLACEHOLDER plugdev

# Enable NetworkManager service
systemctl enable NetworkManager

# Note: For WiFi support, add to /etc/portage/package.use/networkmanager:
# echo "net-wireless/wpa_supplicant dbus" >> /etc/portage/package.use/networkmanager


INNEREOF

# =============================================================================
# INNER SCRIPT PLACEHOLDER REPLACEMENT
# =============================================================================
# Replace placeholders in the inner script with actual configuration values
# =============================================================================

CPUS=$(nproc)

sed -i "s|MAKEOPTS_PLACEHOLDER|-j${CPUS}|g" /mnt/gentoo/root/install_inner.sh
sed -i "s|VIDEO_CARDS_PLACEHOLDER|${VIDEO_CARDS}|g" /mnt/gentoo/root/install_inner.sh
sed -i "s|TIMEZONE_PLACEHOLDER|${TIMEZONE}|g" /mnt/gentoo/root/install_inner.sh
sed -i "s|LOCALE_PLACEHOLDER|${LOCALE}|g" /mnt/gentoo/root/install_inner.sh
sed -i "s|KEYMAP_PLACEHOLDER|${KEYMAP}|g" /mnt/gentoo/root/install_inner.sh
sed -i "s|HOSTNAME_PLACEHOLDER|${HOSTNAME}|g" /mnt/gentoo/root/install_inner.sh
sed -i "s|UUID_LUKS_PLACEHOLDER|${UUID_LUKS}|g" /mnt/gentoo/root/install_inner.sh
sed -i "s|KERNEL_CMDLINE_EXTRA_PLACEHOLDER|${KERNEL_CMDLINE_EXTRA}|g" /mnt/gentoo/root/install_inner.sh
sed -i "s|INSTALL_SUDO_PLACEHOLDER|${INSTALL_SUDO}|g" /mnt/gentoo/root/install_inner.sh
sed -i "s|ROOT_PASSWORD_PLACEHOLDER|${ROOT_PASSWORD}|g" /mnt/gentoo/root/install_inner.sh
sed -i "s|USER_NAME_PLACEHOLDER|${USER_NAME}|g" /mnt/gentoo/root/install_inner.sh
sed -i "s|USER_PASSWORD_PLACEHOLDER|${USER_PASSWORD}|g" /mnt/gentoo/root/install_inner.sh
sed -i "s|USER_GROUPS_PLACEHOLDER|${USER_GROUPS}|g" /mnt/gentoo/root/install_inner.sh
sed -i "s|GPU_TYPE_PLACEHOLDER|${GPU_TYPE}|g" /mnt/gentoo/root/install_inner.sh
sed -i "s|MARCH_FLAGS_PLACEHOLDER|${MARCH_FLAGS}|g" /mnt/gentoo/root/install_inner.sh

# Make inner script executable
chmod +x /mnt/gentoo/root/install_inner.sh

# =============================================================================
# EXECUTE INNER SCRIPT IN CHROOT
# =============================================================================

echo "==> Entering chroot and executing inner script..."
chroot /mnt/gentoo /root/install_inner.sh

# =============================================================================
# CLEANUP & UNMOUNTING
# =============================================================================

echo "==> Cleaning up and unmounting filesystems..."

# Leave working directory
cd /

# Ensure all data is written to disk
sync

# Deactivate swap
if [ "${SWAP_TYPE}" = "partition" ]; then
    swapoff /dev/gentoo/swap 2>/dev/null || true
elif [ "${SWAP_TYPE}" = "file" ]; then
    swapoff /mnt/gentoo/swapfile 2>/dev/null || true
fi

# Kill any processes still using the chroot
if [ -d /mnt/gentoo/proc ]; then
    fuser -km /mnt/gentoo 2>/dev/null || true
    sleep 2
fi

# Unmount filesystems in reverse order
umount -l /mnt/gentoo/run 2>/dev/null || true
umount -l /mnt/gentoo/dev 2>/dev/null || true
umount -l /mnt/gentoo/sys 2>/dev/null || true
umount -l /mnt/gentoo/proc 2>/dev/null || true
umount /mnt/gentoo/efi 2>/dev/null || true
umount /mnt/gentoo 2>/dev/null || true

# Deactivate LVM volume group
vgchange -an gentoo 2>/dev/null || true

# Close LUKS container
cryptsetup close cryptroot 2>/dev/null || true

# =============================================================================
# INSTALLATION COMPLETE
# =============================================================================

echo ""
echo "╔════════════════════════════════════════════════════════════════╗"
echo "║                  INSTALLATION COMPLETED                        ║"
echo "╚════════════════════════════════════════════════════════════════╝"
echo "  1. Type 'reboot' to restart the system"
echo "  2. Remove the installation media"
echo "  3. At boot, enter your LUKS encryption password when prompted"

#I would recommend to use these after the install
#emaint --auto sync
#eix-update
#emerge --oneshot sys-apps/portage
#emerge -vUDN --with-bdeps=y --keep-going --backtrack=50 -j*your cpu cores* -q @world
#systemctl disable NetworkManager-wait-online.service
