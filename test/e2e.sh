#!/usr/bin/env bash
# Installs the chart into the current kubectl context and checks that the agent uploads a complete report.
set -euo pipefail
cd "$(dirname "$0")/.."
token=00000000-0000-4000-8000-000000000000.$(printf '%064d' 0)
site=http://paikata-receiver.default.svc:8081

kubectl apply -f - <<YAML
apiVersion: v1
kind: ConfigMap
metadata: {name: paikata-receiver, namespace: default}
data:
  receiver.py: |
    import json, threading
    from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

    class Report(BaseHTTPRequestHandler):
        def do_POST(self):
            body = self.rfile.read(int(self.headers['Content-Length']))
            kind = {'/api/kubernetes/report': 'REPORT', '/api/kubernetes/web': 'WEB'}.get(self.path)
            if (not kind or self.headers['Authorization'] != 'Bearer $token'
                    or self.headers['Content-Type'] != 'application/json'):
                self.send_response(401)
            else:
                report = json.loads(body)
                print(kind, json.dumps({k: report[k] for k in ('schema_version', 'failed_scopes')}
                                       | {'findings': len(report['findings']),
                                          'scopes': sorted({f['scope'] for f in report['findings']})}), flush=True)
                self.send_response(204)
            self.end_headers()

    # A site without security headers for the agent's web scan to crawl.
    PAGES = {'/': '<html><body><a href="/about">About</a></body></html>',
             '/about': '<html><body><a href="/">Home</a></body></html>'}

    class Site(BaseHTTPRequestHandler):
        def do_GET(self):
            page = PAGES.get(self.path)
            self.send_response(200 if page else 404)
            self.send_header('Content-Type', 'text/html')
            self.end_headers()
            self.wfile.write((page or 'Not found').encode())

    threading.Thread(target=ThreadingHTTPServer(('', 8081), Site).serve_forever, daemon=True).start()
    ThreadingHTTPServer(('', 8080), Report).serve_forever()
---
apiVersion: v1
kind: Pod
metadata: {name: paikata-receiver, namespace: default, labels: {app: paikata-receiver}}
spec:
  containers:
    - name: receiver
      image: docker.io/library/python:3.13-alpine@sha256:2dafa4c95926379dcc636436837cce19e084c7c42cf65f141e011529febca06e
      command: [python3, -u, /etc/receiver/receiver.py]
      volumeMounts: [{name: receiver, mountPath: /etc/receiver}]
  volumes: [{name: receiver, configMap: {name: paikata-receiver}}]
---
apiVersion: v1
kind: Service
metadata: {name: paikata-receiver, namespace: default}
spec:
  selector: {app: paikata-receiver}
  ports: [{name: api, port: 8080}, {name: site, port: 8081}]
YAML
kubectl wait --for=condition=Ready pod/paikata-receiver --timeout=15m

helm upgrade --install paikata-agent charts/paikata-agent -n paikata --create-namespace \
  --set token="$token" --set endpoint=http://paikata-receiver.default.svc:8080 --set "web.origins={$site}"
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

logs=$(kubectl logs paikata-receiver)
report=$(sed -n 's/^REPORT //p' <<<"$logs" | tail -1)
web=$(sed -n 's/^WEB //p' <<<"$logs" | tail -1)
echo "$report"
echo "$web"
python3 - "$report" "$web" "$site" <<'PY'
import json, sys
report = json.loads(sys.argv[1])
assert report['schema_version'] == 1, report
assert report['failed_scopes'] == [], report
assert report['findings'] > 0, report
web = json.loads(sys.argv[2])
assert web['failed_scopes'] == [], web
assert web['findings'] > 0, web
assert f'web:{sys.argv[3]}' in web['scopes'], web
PY
