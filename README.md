# Pencatatan Conorch — Deploy Otomatis EC2 → Minikube → HTTPS.

Alur: **buat EC2 → User Data jalan otomatis → cluster minikube hidup → aplikasi ter-deploy →
sertifikat HTTPS (Let's Encrypt) otomatis terbit.** Tidak ada perintah yang perlu kamu ketik
manual di terminal/SSH — semuanya ada di kolom "User data" saat membuat instance.

## 0. Yang perlu kamu siapkan dulu (sekali saja, sebelum membuat EC2)

| Kebutuhan | Keterangan |
|---|---|
| Akun Docker Hub | Buat repository, mis. `namauser/pencatatan-conorch` |
| Akun GitHub | Repo baru untuk menyimpan isi folder ini (`k8s/`, workflow, `ec2-user-data.sh`) |
| Domain/subdomain | Mis. `app.domainkamu.com`. Wajib ada karena Let's Encrypt harus bisa memvalidasi domain lewat internet — tidak bisa untuk IP publik biasa atau `nip.io` tanpa domain nyata yang kamu kontrol |
| Akun AWS | Untuk membuat EC2 + Elastic IP |

## 1. Siapkan repo GitHub (build image otomatis via GitHub Actions)

1. Buat repo baru di GitHub, push seluruh isi folder ini (`app/`, `.github/`, `k8s/`, `ec2-user-data.sh`).
2. Di repo → **Settings → Secrets and variables → Actions**, tambahkan 2 secret:
   - `DOCKERHUB_USERNAME` = username Docker Hub kamu
   - `DOCKERHUB_TOKEN` = access token Docker Hub (buat di hub.docker.com → Account Settings → Security)
3. Begitu kamu push ke branch `main`, workflow `.github/workflows/docker-build-push.yml`
   otomatis **build image dari `app/Dockerfile` dan push ke Docker Hub** —
   kamu tidak perlu `docker build`/`docker push` manual di komputer sendiri.
4. Cek tab **Actions** di GitHub sampai muncul centang hijau. Setelah itu image
   `namauser/pencatatan-conorch:latest` sudah ada di Docker Hub kamu.

## 2. Arahkan domain ke EC2

1. Alokasikan **Elastic IP** di AWS (EC2 → Elastic IPs → Allocate), supaya IP tidak berubah
   walau instance di-restart.
2. Di penyedia DNS domain kamu, buat **A record**: `app.domainkamu.com → <Elastic IP>`.
   (Boleh dilakukan setelah instance jalan, asal sebelum ingress mencoba minta sertifikat —
   kalau belum sempat propagasi, cert-manager akan otomatis mencoba ulang secara berkala.)

## 3. Siapkan isi `ec2-user-data.sh`

Buka file `ec2-user-data.sh` di repo kamu, isi 4 baris di bagian atas:

```bash
DOCKERHUB_IMAGE="namauser-dockerhub/pencatatan-conorch:latest"
GITHUB_REPO_URL="https://github.com/namauser-github/pencatatan-conorch-k8s.git"
DOMAIN="app.domainkamu.com"
EMAIL="email-kamu@example.com"
```

Commit & push perubahan ini ke GitHub (biar file `k8s/*.yaml` yang di-clone EC2 nanti
sinkron, meski 4 variabel di atas cukup diisi langsung di kolom User Data — lihat langkah 4).

## 4. Buat EC2 instance (satu-satunya langkah manual, lewat Console AWS)

1. **EC2 → Launch instance**.
2. **AMI**: Ubuntu Server 22.04 LTS.
3. **Instance type**: minimal `t3.medium` (2 vCPU/4GB) — minikube butuh resource lumayan.
4. **Key pair**: pilih/boleh buat baru (hanya untuk jaga-jaga kalau mau cek log, bukan untuk
   menjalankan perintah deployment).
5. **Network settings → Security group**: izinkan inbound
   - `SSH (22)` dari IP kamu (opsional, untuk cek log saja)
   - `HTTP (80)` dari `0.0.0.0/0`
   - `HTTPS (443)` dari `0.0.0.0/0`
6. **Storage**: minimal 20 GiB.
7. **Advanced details → User data**: tempelkan **seluruh isi file `ec2-user-data.sh`**
   (yang 4 variabelnya sudah kamu isi di langkah 3).
8. Klik **Launch instance**.
9. Setelah instance running, **associate Elastic IP** yang sudah kamu buat di langkah 2
   ke instance ini (kalau belum dilakukan).

Dari titik ini semuanya berjalan sendiri: EC2 boot → script User Data otomatis
install Docker, kubectl, minikube → start cluster → aktifkan ingress-nginx → clone
manifest dari GitHub → deploy Postgres + aplikasi → install cert-manager → minta
sertifikat HTTPS ke Let's Encrypt lewat HTTP-01 challenge.

## 5. Cek hasilnya

Proses biasanya selesai dalam 5–10 menit. Untuk memastikan (via SSH, opsional, hanya untuk
melihat status — bukan untuk menjalankan deployment):

```bash
tail -f /var/log/user-data.log          # ikuti progres provisioning
kubectl -n taskapp get pods             # pastikan pod web & db Running
kubectl -n taskapp get certificate      # tunggu kolom READY = True
```

Kalau `READY` pada `certificate` sudah `True`, buka `https://app.domainkamu.com` di
browser — aplikasi "Daftar Tugas" akan tampil dengan gembok HTTPS valid dari Let's Encrypt.

## 6. Cara kerja singkat tiap komponen

- **GitHub Actions** — build & push image Docker otomatis setiap kamu mengubah kode di `app/`.
- **`ec2-user-data.sh`** — satu-satunya skrip yang dijalankan cloud-init saat boot; menginstal
  semua tool dan melakukan seluruh `kubectl apply`.
- **minikube (`--driver=docker --ports=80:80,443:443`)** — membuat node Kubernetes di dalam
  container Docker pada EC2, dengan port node 80/443 dipetakan ke port host EC2 80/443.
- **ingress-nginx (`hostNetwork: true`)** — controller mendengarkan langsung di port 80/443
  node, sehingga trafik dari internet sampai ke Service aplikasi.
- **`k8s/02-postgres.yaml`** — StatefulSet Postgres dengan PVC (data task tersimpan permanen
  selama volume minikube ada).
- **`k8s/03-app.yaml`** — Deployment 2 replica aplikasi Flask, image diambil dari Docker Hub.
- **cert-manager + `k8s/05-cluster-issuer.yaml`** — mendaftar ke Let's Encrypt dan memegang
  proses pembaruan sertifikat otomatis tiap ~60 hari.
- **`k8s/04-ingress.yaml`** — rute `DOMAIN` → Service `web`, dengan anotasi
  `cert-manager.io/cluster-issuer` yang memicu penerbitan sertifikat untuk `secretName: web-tls`.

## 7. Troubleshooting singkat

| Gejala | Cek |
|---|---|
| `certificate` tidak kunjung `READY` | `kubectl -n taskapp describe certificate web-tls` dan `kubectl -n taskapp describe challenge` — biasanya DNS belum menunjuk ke Elastic IP, atau port 80 belum terbuka di Security Group |
| Pod `web` `CrashLoopBackOff` | `kubectl -n taskapp logs deploy/web` — cek koneksi ke Postgres / isi secret `db-secret` |
| `minikube start` gagal | Pastikan tipe instance punya ≥4GB RAM; cek `/var/log/user-data.log` |
