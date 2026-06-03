#!/bin/bash
# =============================================================================
# TD Kubernetes - Script de déploiement complet (Séance 1 + Séance 2)
# WSL/Ubuntu - Exécuter avec : bash setup-k8s-td.sh
# =============================================================================

# set -e  # Stoppe le script en cas d'erreur

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
NC='\033[0m'

step() { echo -e "\n${CYAN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"; echo -e "${GREEN}▶ $1${NC}"; echo -e "${CYAN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"; }
info()  { echo -e "${BLUE}  ℹ  $1${NC}"; }
warn()  { echo -e "${YELLOW}  ⚠  $1${NC}"; }
ok()    { echo -e "${GREEN}  ✓  $1${NC}"; }

# =============================================================================
step "1/12 - Mise à jour du système"
# =============================================================================
sudo apt-get update -q && sudo apt-get upgrade -y -q
ok "Système à jour"

# =============================================================================
step "2/12 - Installation de kubectl"
# =============================================================================
if command -v kubectl &>/dev/null; then
  ok "kubectl déjà installé"
else
  info "Téléchargement de kubectl..."
  KUBECTL_VER=$(curl -Ls https://dl.k8s.io/release/stable.txt)
  curl -LO "https://dl.k8s.io/release/${KUBECTL_VER}/bin/linux/amd64/kubectl"
  sudo install -o root -g root -m 0755 kubectl /usr/local/bin/kubectl
  rm kubectl
  ok "kubectl installé"
fi
kubectl version --client

# =============================================================================
step "3/12 - Installation de Minikube"
# =============================================================================
if command -v minikube &>/dev/null; then
  ok "Minikube déjà installé"
else
  info "Téléchargement de Minikube..."
  curl -LO https://storage.googleapis.com/minikube/releases/latest/minikube-linux-amd64
  sudo install minikube-linux-amd64 /usr/local/bin/minikube && rm minikube-linux-amd64
  ok "Minikube installé"
fi
minikube version

# Ajouter l'utilisateur au groupe docker si nécessaire
if ! groups "$USER" | grep -q docker; then
  warn "Ajout de $USER au groupe docker..."
  sudo usermod -aG docker "$USER"
  warn "Reconnectez-vous ou lancez : newgrp docker"
fi

# =============================================================================
step "4/12 - Démarrage du cluster Minikube"
# =============================================================================
MINIKUBE_STATUS=$(minikube status --format='{{.Host}}' 2>/dev/null || echo "Stopped")
if [ "$MINIKUBE_STATUS" = "Running" ]; then
  ok "Cluster déjà en cours d'exécution"
else
  info "Démarrage du cluster (peut prendre 2-5 min au premier lancement)..."
  minikube start --driver=docker
fi
kubectl get nodes
ok "Nœud prêt"

# =============================================================================
step "5/12 - Création du dossier de travail et des fichiers YAML"
# =============================================================================
mkdir -p ~/cours-k8s
cd ~/cours-k8s
info "Dossier : $(pwd)"

# ── namespace.yaml ──────────────────────────────────────────────────────────
cat > namespace.yaml << 'YAML'
apiVersion: v1
kind: Namespace
metadata:
  name: supervision
YAML

# ── prometheus-config.yaml ──────────────────────────────────────────────────
cat > prometheus-config.yaml << 'YAML'
apiVersion: v1
kind: ConfigMap
metadata:
  name: prometheus-config
  namespace: supervision
data:
  prometheus.yml: |
    global:
      scrape_interval: 15s
    scrape_configs:
      - job_name: 'prometheus'
        static_configs:
          - targets: ['localhost:9090']
      - job_name: 'node-exporter'
        static_configs:
          - targets: ['node-exporter:9100']
YAML

# ── prometheus-pvc.yaml ─────────────────────────────────────────────────────
cat > prometheus-pvc.yaml << 'YAML'
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: prometheus-pvc
  namespace: supervision
spec:
  accessModes:
    - ReadWriteOnce
  resources:
    requests:
      storage: 2Gi
  storageClassName: standard
YAML

# ── prometheus-deployment.yaml ──────────────────────────────────────────────
cat > prometheus-deployment.yaml << 'YAML'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: prometheus
  namespace: supervision
spec:
  replicas: 1
  selector:
    matchLabels:
      app: prometheus
  template:
    metadata:
      labels:
        app: prometheus
    spec:
      containers:
        - name: prometheus
          image: prom/prometheus:v2.51.0
          args:
            - "--config.file=/etc/prometheus/prometheus.yml"
            - "--storage.tsdb.path=/prometheus"
            - "--storage.tsdb.retention.time=7d"
          ports:
            - containerPort: 9090
          volumeMounts:
            - name: prometheus-config-volume
              mountPath: /etc/prometheus
            - name: prometheus-storage
              mountPath: /prometheus
      volumes:
        - name: prometheus-config-volume
          configMap:
            name: prometheus-config
        - name: prometheus-storage
          persistentVolumeClaim:
            claimName: prometheus-pvc
YAML

# ── prometheus-service.yaml ─────────────────────────────────────────────────
cat > prometheus-service.yaml << 'YAML'
apiVersion: v1
kind: Service
metadata:
  name: prometheus
  namespace: supervision
spec:
  type: NodePort
  selector:
    app: prometheus
  ports:
    - port: 9090
      targetPort: 9090
      nodePort: 30090
YAML

# ── node-exporter.yaml ──────────────────────────────────────────────────────
cat > node-exporter.yaml << 'YAML'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: node-exporter
  namespace: supervision
spec:
  replicas: 1
  selector:
    matchLabels:
      app: node-exporter
  template:
    metadata:
      labels:
        app: node-exporter
    spec:
      containers:
        - name: node-exporter
          image: prom/node-exporter:v1.7.0
          ports:
            - containerPort: 9100
---
apiVersion: v1
kind: Service
metadata:
  name: node-exporter
  namespace: supervision
spec:
  selector:
    app: node-exporter
  ports:
    - port: 9100
      targetPort: 9100
YAML

# ── grafana-secret.yaml ─────────────────────────────────────────────────────
# admin    -> YWRtaW4=
# admin123 -> YWRtaW4xMjM=
cat > grafana-secret.yaml << 'YAML'
apiVersion: v1
kind: Secret
metadata:
  name: grafana-secret
  namespace: supervision
type: Opaque
data:
  admin-user: YWRtaW4=
  admin-password: YWRtaW4xMjM=
YAML

# ── grafana-pvc.yaml ────────────────────────────────────────────────────────
cat > grafana-pvc.yaml << 'YAML'
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: grafana-pvc
  namespace: supervision
spec:
  accessModes:
    - ReadWriteOnce
  resources:
    requests:
      storage: 1Gi
  storageClassName: standard
YAML

# ── grafana-deployment.yaml ─────────────────────────────────────────────────
cat > grafana-deployment.yaml << 'YAML'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: grafana
  namespace: supervision
spec:
  replicas: 1
  selector:
    matchLabels:
      app: grafana
  template:
    metadata:
      labels:
        app: grafana
    spec:
      containers:
        - name: grafana
          image: grafana/grafana:10.4.2
          ports:
            - containerPort: 3000
          env:
            - name: GF_SECURITY_ADMIN_USER
              valueFrom:
                secretKeyRef:
                  name: grafana-secret
                  key: admin-user
            - name: GF_SECURITY_ADMIN_PASSWORD
              valueFrom:
                secretKeyRef:
                  name: grafana-secret
                  key: admin-password
          volumeMounts:
            - name: grafana-storage
              mountPath: /var/lib/grafana
      volumes:
        - name: grafana-storage
          persistentVolumeClaim:
            claimName: grafana-pvc
YAML

# ── grafana-service.yaml ────────────────────────────────────────────────────
cat > grafana-service.yaml << 'YAML'
apiVersion: v1
kind: Service
metadata:
  name: grafana
  namespace: supervision
spec:
  type: NodePort
  selector:
    app: grafana
  ports:
    - port: 3000
      targetPort: 3000
      nodePort: 30300
YAML

# ── nginx.yaml ──────────────────────────────────────────────────────────────
cat > nginx.yaml << 'YAML'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: nginx
  namespace: supervision
spec:
  replicas: 1
  selector:
    matchLabels:
      app: nginx
  template:
    metadata:
      labels:
        app: nginx
    spec:
      containers:
        - name: nginx
          image: nginx:1.25.4
          ports:
            - containerPort: 80
---
apiVersion: v1
kind: Service
metadata:
  name: nginx
  namespace: supervision
spec:
  type: NodePort
  selector:
    app: nginx
  ports:
    - port: 80
      targetPort: 80
      nodePort: 30080
YAML

ok "10 fichiers YAML créés dans ~/cours-k8s"
ls -1 ~/cours-k8s/

# =============================================================================
step "6/12 - Création du namespace supervision"
# =============================================================================
kubectl apply -f namespace.yaml
kubectl config set-context --current --namespace=supervision
ok "Namespace 'supervision' créé et défini par défaut"

# =============================================================================
step "7/12 - Déploiement de Prometheus"
# =============================================================================
kubectl apply -f prometheus-config.yaml
kubectl apply -f prometheus-pvc.yaml
kubectl apply -f prometheus-deployment.yaml
kubectl apply -f prometheus-service.yaml
ok "Prometheus appliqué (ConfigMap + PVC + Deployment + Service)"

# =============================================================================
step "8/12 - Déploiement du node-exporter"
# =============================================================================
kubectl apply -f node-exporter.yaml
ok "node-exporter appliqué (Deployment + Service)"

# =============================================================================
step "9/12 - Déploiement de Grafana"
# =============================================================================
kubectl apply -f grafana-secret.yaml
kubectl apply -f grafana-pvc.yaml
kubectl apply -f grafana-deployment.yaml
kubectl apply -f grafana-service.yaml
ok "Grafana appliqué (Secret + PVC + Deployment + Service)"

# =============================================================================
step "10/12 - Déploiement de nginx (démo scalabilité)"
# =============================================================================
kubectl apply -f nginx.yaml
ok "nginx appliqué"

# =============================================================================
step "11/12 - Attente que tous les Pods soient Running"
# =============================================================================
info "Attente du démarrage des Pods (téléchargement des images ~1 Go)..."
info "Ctrl+C pour interrompre si besoin."

TIMEOUT=600
ELAPSED=0
while true; do
  NOT_READY=$(kubectl get pods -n supervision --no-headers 2>/dev/null | grep -vc "Running\|Completed")
  TOTAL=$(kubectl get pods -n supervision --no-headers 2>/dev/null | wc -l)
  echo -ne "\r  Pods en cours : $((TOTAL - NOT_READY))/${TOTAL}  (${ELAPSED}s)   "
  [ "$NOT_READY" -eq 0 ] && [ "$TOTAL" -gt 0 ] && break
  sleep 5
  ELAPSED=$((ELAPSED + 5))
  if [ "$ELAPSED" -ge "$TIMEOUT" ]; then
    echo ""
    warn "Timeout. Vérifiez manuellement : kubectl get pods -n supervision"
    break
  fi
done
echo ""
kubectl get pods -n supervision

# =============================================================================
step "12/12 - URLs d'accès"
# =============================================================================
NODE_IP=$(kubectl get nodes -o jsonpath='{.items[0].status.addresses[?(@.type=="InternalIP")].address}' 2>/dev/null || echo "?")

echo ""
echo -e "${GREEN}╔══════════════════════════════════════════════════════════════╗${NC}"
echo -e "${GREEN}║           STACK DE SUPERVISION DÉPLOYÉE !  🚀               ║${NC}"
echo -e "${GREEN}╠══════════════════════════════════════════════════════════════╣${NC}"
printf "${GREEN}║  %-60s║${NC}\n" "IP nœud Minikube : $NODE_IP"
echo -e "${GREEN}╠══════════════════════════════════════════════════════════════╣${NC}"
printf "${GREEN}║  %-60s║${NC}\n" "Prometheus  →  http://${NODE_IP}:30090"
printf "${GREEN}║  %-60s║${NC}\n" "Grafana     →  http://${NODE_IP}:30300"
printf "${GREEN}║  %-60s║${NC}\n" "             login: admin / admin123"
printf "${GREEN}║  %-60s║${NC}\n" "nginx       →  http://${NODE_IP}:30080"
echo -e "${GREEN}╚══════════════════════════════════════════════════════════════╝${NC}"

echo ""
warn "Si ces URLs ne répondent pas dans votre navigateur WSL/Windows,"
warn "ouvrez un 2ème terminal et lancez (laisser tourner) :"
echo -e "  ${YELLOW}minikube service prometheus -n supervision --url${NC}"
echo -e "  ${YELLOW}minikube service grafana    -n supervision --url${NC}"
echo -e "  ${YELLOW}minikube service nginx      -n supervision --url${NC}"

echo ""
echo -e "${CYAN}━━━━ Commandes utiles ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
echo "  kubectl get all -n supervision                    # Vue d'ensemble"
echo "  kubectl get pods -n supervision -w                # Surveiller"
echo "  kubectl logs -l app=prometheus                    # Logs Prometheus"
echo "  kubectl logs -l app=grafana                       # Logs Grafana"
echo "  kubectl describe node minikube                    # Info nœud"
echo ""
echo -e "${CYAN}━━━━ Séance 2 - Scalabilité nginx ━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
echo "  kubectl scale deployment nginx -n supervision --replicas=3"
echo "  kubectl get pods -n supervision -l app=nginx -w"
echo "  kubectl delete pod -n supervision \$(kubectl get pod -n supervision -l app=nginx -o name | head -1)"
echo "  kubectl rollout status deployment nginx -n supervision"
echo "  kubectl rollout undo deployment nginx -n supervision"
echo "  kubectl scale deployment nginx -n supervision --replicas=1"
echo ""
echo -e "${CYAN}━━━━ Arrêt propre ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
echo "  minikube stop    # Arrête (données PVC conservées)"
echo "  minikube delete  # Supprime tout"
echo ""

echo -e "${CYAN}━━━━ Grafana - configuration post-déploiement ━━━━━━━━━━━━━━━━${NC}"
echo "  1. Ouvrir Grafana dans le navigateur"
echo "  2. Connections → Data sources → Add → Prometheus"
echo "     URL : http://prometheus:9090  → Save & test"
echo "  3. Dashboards → New → Import → ID 1860 → Load → Import"
echo ""
ok "Tout est prêt ! Bonne exploration 🎉"