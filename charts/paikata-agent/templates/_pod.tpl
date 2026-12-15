{{- define "paikata-agent.job" -}}
backoffLimit: 1
activeDeadlineSeconds: 1800
template:
  metadata:
    labels: {app.kubernetes.io/name: paikata-agent, app.kubernetes.io/instance: {{ .Release.Name }}}
  spec:
    serviceAccountName: {{ .Release.Name }}
    automountServiceAccountToken: false
    restartPolicy: Never
    securityContext: {runAsNonRoot: true, runAsUser: 1000, runAsGroup: 1000, seccompProfile: {type: RuntimeDefault}}
    initContainers:
      - name: review
        image: {{ printf "%s:%s" .Values.image.repository .Values.image.tag | quote }}
        args: [cluster, --kubeconfig, /etc/paikata/kubeconfig, --target, cluster, --offline, --out, /work/report]
        env:
          - {name: HOME, value: /work/home}
          - {name: TMPDIR, value: /work}
        securityContext: {allowPrivilegeEscalation: false, readOnlyRootFilesystem: true, capabilities: {drop: [ALL]}}
        resources: {{ toJson .Values.resources.review }}
        volumeMounts:
          - {name: work, mountPath: /work}
          - {name: config, mountPath: /etc/paikata, readOnly: true}
          - {name: identity, mountPath: /var/run/paikata, readOnly: true}
    containers:
      - name: upload
        image: {{ printf "%s:%s" .Values.image.repository .Values.image.tag | quote }}
        command: [curl, -fsS, --retry, "3", --retry-all-errors, --max-time, "300", -H, "@/etc/paikata-token/header", -H, "Content-Type: application/json", --data-binary, "@/work/report/findings.json", {{ printf "%s/api/kubernetes/report" (trimSuffix "/" .Values.endpoint) | quote }}]
        securityContext: {allowPrivilegeEscalation: false, readOnlyRootFilesystem: true, capabilities: {drop: [ALL]}}
        resources: {{ toJson .Values.resources.upload }}
        volumeMounts:
          - {name: work, mountPath: /work, readOnly: true}
          - {name: token, mountPath: /etc/paikata-token, readOnly: true}
    volumes:
      - {name: work, emptyDir: {sizeLimit: 1Gi}}
      - {name: config, configMap: {name: {{ .Release.Name }}}}
      - {name: token, secret: {secretName: {{ .Values.existingSecret | default .Release.Name }}}}
      - name: identity
        projected:
          sources:
            - serviceAccountToken: {path: token, expirationSeconds: 3600}
            - configMap: {name: kube-root-ca.crt, items: [{key: ca.crt, path: ca.crt}]}
{{- end -}}
