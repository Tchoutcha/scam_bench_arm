#!/usr/bin/env bash
set -euo pipefail
VER=8.4.2
SRC=$HOME/redis-$VER

sudo apt-get update -q
sudo apt-get install -y -q build-essential pkg-config wget


sudo systemctl disable --now redis-server 2>/dev/null || true

if [ ! -d "$SRC" ]; then
  cd "$HOME"
  wget -q "https://download.redis.io/releases/redis-$VER.tar.gz" -O redis-$VER.tar.gz \
    || wget -q "https://github.com/redis/redis/archive/refs/tags/$VER.tar.gz" -O redis-$VER.tar.gz
  tar xzf redis-$VER.tar.gz
fi
cd "$SRC"
make -j4 BUILD_TLS=no
sudo make install PREFIX=/usr/local

echo
/usr/local/bin/redis-server --version
command -v stress-ng taskset >/dev/null && echo "stress-ng et taskset : OK"


sudo pkill -x redis-server || true; sleep 0.5
sudo /usr/local/bin/redis-server --port 6379 --bind 0.0.0.0 --protected-mode no \
  --save "" --appendonly no --io-threads 5 --daemonize yes --pidfile /tmp/rd.pid --dir /tmp
sleep 1
pid=$(cat /tmp/rd.pid)
echo "Threads de redis-server (pid $pid) :"
for t in /proc/$pid/task/*; do echo "  ${t##*/}  $(cat $t/comm)"; done
/usr/local/bin/redis-cli -p 6379 ping
sudo pkill -x redis-server
echo "Installation terminée."
