MANIFEST_BRANCH="factory-octopus-11512.B"
DATE_KERN="2021-02-09 06:15:38 +0000"

export DEPOT_TOOLS_UPDATE=0
rm -rf /tmp/depot_tools_rolledback
git clone https://chromium.googlesource.com/chromium/tools/depot_tools.git /tmp/depot_tools_rolledback
cd /tmp/depot_tools_rolledback
git checkout $(git rev-list -n 1 --before="$DATE_KERN" HEAD)
export PATH=/tmp/depot_tools_rolledback:$PATH

rm -rf ~/chromiumos
mkdir ~/chromiumos
cd ~/chromiumos
repo init -u https://chromium.googlesource.com/chromiumos/manifest/ -b $MANIFEST_BRANCH
repo sync -j$(nproc) -c

repo forall -c 'git checkout $(git rev-list -n 1 --before="$DATE_KERN" HEAD)'