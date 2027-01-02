{{- /*
The grant `buckets` on kind, in RustFS. On EKS the buckets are in S3, and Terraform makes them (roadmap, Phase D).
A pod gets in with the token of its ServiceAccount: a policy of the cluster gives it to the identities in these ConfigMaps
(environments/kind/rustfs/manifests/prereq/web-identity.yaml), and the job here makes the buckets and the rights.
*/ -}}
{{- define "tenant.buckets" }}
{{- $tenant := .Values.tenant.metadata.name }}
{{- $buckets := .Values.tenant.spec.grants.buckets | default list }}
{{- $statements := dict }}
{{- $names := list }}
{{- $sid := printf "tenant-%s" $tenant }}
{{- range $bucket := $buckets }}
{{-   $names = append $names .name }}
{{- /* `databases` has the rights of readWrite. What is different is who gets a pod with that ServiceAccount: policy.pods. */}}
{{-   $write := list "s3:GetObject" "s3:PutObject" "s3:DeleteObject" "s3:AbortMultipartUpload" "s3:ListMultipartUploadParts" }}
{{-   range $field, $actions := dict "read" (list "s3:GetObject") "readWrite" $write "databases" $write }}
{{-     range get $bucket $field | default list }}
{{-       $_ := set $statements . (concat (get $statements . | default list) (list
            (dict "Sid" $sid "Effect" "Allow" "Action" (list "s3:ListBucket" "s3:GetBucketLocation" "s3:ListBucketMultipartUploads") "Resource" (list (printf "arn:aws:s3:::%s" $bucket.name)))
            (dict "Sid" $sid "Effect" "Allow" "Action" $actions "Resource" (list (printf "arn:aws:s3:::%s/*" $bucket.name))))) }}
{{-     end }}
{{-   end }}
{{- end }}
{{- $identities := list }}
{{- $keys := dict }}
{{- $files := dict "tenant" $tenant "prefixes" (printf "%s\n" (join "\n" .Values.tenant.spec.grants.namespaces.prefixes)) "buckets" (printf "%s\n" (join "\n" $names)) }}
{{- range $i, $identity := keys $statements | sortAlpha }}
{{-   $name := printf "system:serviceaccount:%s" ($identity | replace "/" ":") }}
{{-   $identities = append $identities $name }}
{{-   $_ := set $keys ($identity | replace "/" "_") (printf "The buckets of the tenant %s" $tenant) }}
{{-   $_ := set $files (printf "policy-%d.json" $i) (dict "Version" "2012-10-17" "Statement" (get $statements $identity) | toJson) }}
{{- end }}
{{- $_ := set $files "identities" (printf "%s\n" (join "\n" $identities)) }}
{{- if $keys }}
apiVersion: v1
kind: ConfigMap
metadata:
  name: tenant-{{ $tenant }}-web-identity
  namespace: rustfs
  labels:
    {{- include "tenant.labels" . | nindent 4 }}
    platform.karchistrate.dev/web-identity: "true"
data:
  {{- toYaml $keys | nindent 2 }}
---
{{- end }}
{{- include "tenant.job" (dict "root" $ "name" "buckets" "namespace" "rustfs" "scripts" (list "rustfs.sh") "image" "rc:v0.1.38" "user" 100 "group" 101
      "command" (list "/bin/sh" "/scripts/rustfs.sh") "podLabels" (dict "app" "rustfs-iam") "volumes" (dict "ca" (dict "configMap" (dict "name" "platform-ca-bundle")))
      "grants" $files
      "env" (list (dict "name" "HOME" "value" "/tmp") (dict "name" "RUSTFS_URL" "value" "https://rustfs-svc.rustfs.svc.cluster.local:9000") (dict "name" "CA_FILE" "value" "/ca/ca.crt")
        (include "tenant.env" (list "RUSTFS_ACCESS_KEY" "rustfs-root-credentials" "RUSTFS_ACCESS_KEY") | fromYaml)
        (include "tenant.env" (list "RUSTFS_SECRET_KEY" "rustfs-root-credentials" "RUSTFS_SECRET_KEY") | fromYaml))) }}
{{- end }}
