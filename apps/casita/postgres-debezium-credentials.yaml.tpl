{{- $password := "" -}}
{{- range listSecrets "1239898e-9537-423b-a106-50ddca4bb1a1" "prod" "/postgres" -}}
  {{- if eq .Key "DEBEZIUM_PASSWORD" -}}
    {{- $password = .Value -}}
  {{- end -}}
{{- end -}}
{{- if eq $password "" -}}
  {{- fail "Missing DEBEZIUM_PASSWORD in Infisical prod /postgres" -}}
{{- end -}}
apiVersion: v1
kind: Secret
metadata:
  name: casita-debezium-credentials
  namespace: casita
  labels:
    cnpg.io/reload: "true"
type: kubernetes.io/basic-auth
data:
  username: {{ "debezium" | b64enc | quote }}
  password: {{ $password | b64enc | quote }}
