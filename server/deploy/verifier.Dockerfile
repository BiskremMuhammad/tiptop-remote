# What tiptop-verify checks our images with. Nothing is ever built from this. It is written this way because Dependabot can then raise it.
FROM ghcr.io/sigstore/cosign/cosign:v3.1.7@sha256:14c59b6bf8c81a92558aef3628978860e0ca4997797cff8d1bb363d61266134d
