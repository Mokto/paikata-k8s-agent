#!/usr/bin/env bash
# Installs the chart into the current kubectl context and checks that the agent uploads a complete report.
set -euo pipefail
cd "$(dirname "$0")/.."
token=00000000-0000-4000-8000-000000000000.$(printf '%064d' 0)
image=$(helm template paikata-agent charts/paikata-agent | awk '$1 == "image:" {gsub(/"/, "", $2); print $2; exit}')

kubectl apply -f - <<YAML
apiVersion: v1
kind: ConfigMap
metadata: {name: paikata-receiver, namespace: default}
data:
  receiver.py: |
    import json
    from http.server import BaseHTTPRequestHandler, HTTPServer

    class Report(BaseHTTPRequestHandler):
        def do_POST(self):
            body = self.rfile.read(int(self.headers['Content-Length']))
            if (self.path != '/api/kubernetes/report' or self.headers['Authorization'] != 'Bearer $token'
                    or self.headers['Content-Type'] != 'application/json'):
                self.send_response(401)
            else:
                report = json.loads(body)
                print('REPORT', json.dumps({k: report[k] for k in ('schema_version', 'failed_scopes')}
                                           | {'findings': len(report['findings'])}), flush=True)
                self.send_response(204)
            self.end_headers()

    HTTPServer(('', 8080), Report).serve_forever()
---
apiVersion: v1
kind: Pod
metadata: {name: paikata-receiver, namespace: default, labels: {app: paikata-receiver}}
spec:
  containers:
    - name: receiver
      image: $image
      command: [python3, /etc/receiver/receiver.py]
      volumeMounts: [{name: receiver, mountPath: /etc/receiver}]
  volumes: [{name: receiver, configMap: {name: paikata-receiver}}]
---
apiVersion: v1
kind: Service
metadata: {name: paikata-receiver, namespace: default}
spec:
  selector: {app: paikata-receiver}
  ports: [{port: 8080}]
YAML
kubectl wait --for=condition=Ready pod/paikata-receiver --timeout=15m

helm upgrade --install paikata-agent charts/paikata-agent -n paikata --create-namespace \
  --set token="$token" --set endpoint=http://paikata-receiver.default.svc:8080
for _ in $(seq 180); do
  state=$(kubectl get job -n paikata paikata-agent-1 -o jsonpath='{range .status.conditions[?(@.status=="True")]}{.type} {end}')
  [[ $state == *Complete* || $state == *Failed* ]] && break
  sleep 5
done
if [[ $state != *Complete* ]]; then
  kubectl describe pods -n paikata
  kubectl logs -n paikata -l app.kubernetes.io/name=paikata-agent --all-containers --tail=50 || true
  echo "The agent job did not complete (${state:-still running})" >&2
  exit 1
fi

report=$(kubectl logs paikata-receiver | sed -n 's/^REPORT //p' | tail -1)
echo "$report"
python3 - "$report" <<'PY'
import json, sys
report = json.loads(sys.argv[1])
assert report['schema_version'] == 1, report
assert report['failed_scopes'] == [], report
assert report['findings'] > 0, report
PY
