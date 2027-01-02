# Nova AI protocol v1
HTTPS required on non-loopback listeners; bearer credential for every API except pairing. JSON UTF-8. Pair invitation is 256-bit, single use, 5 minute validity; device credential is 384-bit, revocable, hashed at rest. QR contains address, host_id, invitation, expires, optional SHA256 leaf certificate pin.
- POST /v1/pair {invitation,name}
- GET /v1/status, /v1/models, /v1/metrics, /v1/projects, /v1/skills, /v1/devices, /v1/chats, /v1/jobs, /v1/approvals
- POST /v1/jobs {request_id,prompt,model,mode,project?,chat?,options?}; request_id is idempotency key.
- GET /v1/jobs/{id}; POST /v1/jobs/{id}/cancel
- GET /v1/jobs/{id}/events?after=SEQ (max 200); /stream?after=SEQ (SSE, closes after 25 s so reconnect)
- POST /v1/approvals/{id}/resolve {approved:boolean}
- GET /v1/chats/{id}/messages; POST /v1/chats/{id}/update; POST /v1/chats/{id}/delete (requires no active job; removes chat, messages and related job history)
- GET /v1/projects/{id}/files?path=relative, /file?path=relative
- POST /v1/devices/{id}/revoke; POST /v1/push {token}
All job life cycles are independent of the HTTP connection. Terminal states: completed, needs_review, failed, cancelled, interrupted, length.
