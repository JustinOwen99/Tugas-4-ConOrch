#!/bin/bash
# ============================================================================
# User Data EC2 - Otomatisasi penuh: provisioning -> minikube -> deploy -> HTTPS
# OS target: Ubuntu 22.04 LTS. Instance disarankan: t3.medium (2 vCPU/4GB) ke atas.
# Semua log tersimpan di: /var/log/user-data.log
# ============================================================================
set -euxo pipefail
exec > >(tee -a /var/log/user-data.log) 2>&1

# ====================== ISI 4 VARIABEL INI SEBELUM DIPAKAI ======================
DOCKERHUB_IMAGE="justinowen/pencatatan-conorch:latest"   # image yang sudah di-push ke Docker Hub
GITHUB_REPO_URL="https://github.com/JustinOwen99/Tugas-4-ConOrch.git"  # repo berisi folder k8s/
DOMAIN="tara.fti.ukdw.ac.id"          # subdomain yang A record-nya sudah diarahkan ke Elastic IP EC2 ini
EMAIL="71241129@students.ukdw.ac.id"       # email untuk registrasi akun Let's Encrypt
# ==================================================================================

export DEBIAN_FRONTEND=noninteractive

### 1) Paket dasar + Docker
apt-get update -y
apt-get install -y docker.io conntrack socat git curl jq apache2-utils
systemctl enable docker --now
usermod -aG docker ubuntu || true

### 2) kubectl
KVER=$(curl -L -s https://dl.k8s.io/release/stable.txt)
curl -L -o /usr/local/bin/kubectl "https://dl.k8s.io/release/${KVER}/bin/linux/amd64/kubectl"
chmod +x /usr/local/bin/kubectl

### 3) minikube
curl -L -o /usr/local/bin/minikube https://storage.googleapis.com/minikube/releases/latest/minikube-linux-amd64
chmod +x /usr/local/bin/minikube

export HOME=/root

### 4) Jalankan cluster minikube (driver docker), expose port 80/443 host -> node minikube
minikube start \
  --driver=docker \
  --force \
  --cpus=2 \
  --memory=3072mb \
  --ports=80:80,443:443

kubectl wait --for=condition=Ready nodes --all --timeout=300s

### 5) Aktifkan ingress controller
minikube addons enable ingress
kubectl -n ingress-nginx rollout status deploy/ingress-nginx-controller --timeout=180s

# Pindahkan controller ke hostNetwork agar port 80/443 node = port 80/443 ingress
kubectl -n ingress-nginx patch deployment ingress-nginx-controller --type=json -p='[
  {"op":"add","path":"/spec/template/spec/hostNetwork","value":true},
  {"op":"replace","path":"/spec/template/spec/dnsPolicy","value":"ClusterFirstWithHostNet"}
]'

# Pindahkan port admission-webhook dari 8443 -> 8444.
# WAJIB: begitu hostNetwork aktif, port 8443 bentrok dengan API server minikube
# sendiri (yang juga memakai hostNetwork di port 8443), sehingga pod ingress-nginx
# akan selamanya "Pending" (FailedScheduling: didn't have free ports) tanpa patch ini.
kubectl -n ingress-nginx patch deployment ingress-nginx-controller --type=json -p='[
  {"op":"replace","path":"/spec/template/spec/containers/0/args/7","value":"--validating-webhook=:8444"},
  {"op":"replace","path":"/spec/template/spec/containers/0/ports/2/containerPort","value":8444}
]'
kubectl -n ingress-nginx patch service ingress-nginx-controller-admission --type=json -p='[
  {"op":"replace","path":"/spec/ports/0/targetPort","value":8444}
]'

kubectl -n ingress-nginx rollout status deploy/ingress-nginx-controller --timeout=180s

### 6) Ambil manifest YAML dari GitHub
rm -rf /opt/app-repo
git clone --depth 1 "$GITHUB_REPO_URL" /opt/app-repo

### 7) Namespace + Secret DB (password random, tidak pernah disimpan di Git)
kubectl apply -f /opt/app-repo/k8s/00-namespace.yaml

DB_PASS=$(openssl rand -base64 16)
kubectl -n taskapp create secret generic db-secret \
  --from-literal=POSTGRES_PASSWORD="${DB_PASS}" \
  --dry-run=client -o yaml | kubectl apply -f -

### 8) Deploy database & aplikasi (ganti placeholder image dulu)
kubectl apply -f /opt/app-repo/k8s/02-postgres.yaml

sed "s|__DOCKERHUB_IMAGE__|${DOCKERHUB_IMAGE}|" /opt/app-repo/k8s/03-app.yaml > /tmp/03-app.yaml
kubectl apply -f /tmp/03-app.yaml

kubectl -n taskapp rollout status statefulset/db --timeout=300s
kubectl -n taskapp rollout status deploy/web --timeout=300s

### 9) Install cert-manager (selalu ambil rilis stabil terbaru)
kubectl apply -f https://github.com/cert-manager/cert-manager/releases/latest/download/cert-manager.yaml
kubectl -n cert-manager rollout status deploy/cert-manager --timeout=240s
kubectl -n cert-manager rollout status deploy/cert-manager-webhook --timeout=240s
kubectl -n cert-manager rollout status deploy/cert-manager-cainjector --timeout=240s
sleep 15   # beri jeda agar webhook benar-benar siap menerima resource baru

### 10) ClusterIssuer Let's Encrypt
sed "s|__EMAIL__|${EMAIL}|" /opt/app-repo/k8s/05-cluster-issuer.yaml > /tmp/05-cluster-issuer.yaml
kubectl apply -f /tmp/05-cluster-issuer.yaml

### 11) Ingress -> otomatis memicu permintaan sertifikat HTTPS (HTTP-01 challenge)
sed "s|__DOMAIN__|${DOMAIN}|g" /opt/app-repo/k8s/04-ingress.yaml > /tmp/04-ingress.yaml
kubectl apply -f /tmp/04-ingress.yaml

echo "=================================================================="
echo "PROVISIONING SELESAI."
echo "Pantau status sertifikat dengan: kubectl -n taskapp get certificate"
echo "Akses aplikasi di: https://${DOMAIN}"
echo "=================================================================="
