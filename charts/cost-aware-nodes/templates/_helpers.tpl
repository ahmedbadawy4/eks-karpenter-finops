{{- define "cost-aware-nodes.labels" -}}
app.kubernetes.io/name: cost-aware-nodes
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ .Chart.Name }}-{{ .Chart.Version }}
{{- end }}

{{- define "cost-aware-nodes.nodeClassRef" -}}
{{- if eq .Values.provider "aws" -}}
group: karpenter.k8s.aws
kind: EC2NodeClass
{{- else if eq .Values.provider "kwok" -}}
group: karpenter.kwok.sh
kind: KWOKNodeClass
{{- else -}}
{{- fail (printf "provider must be aws or kwok, got %q" .Values.provider) -}}
{{- end }}
name: {{ .Values.nodeClass.name }}
{{- end }}
