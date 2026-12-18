# a2a-backend-grpc

gRPC binding for [`a2a-protocol`](https://github.com/egao1980/a2a-protocol) via
[`rpc-protocol-grpc`](https://github.com/egao1980/rpc-protocol-grpc).

Official service path: `/lf.a2a.v1.A2AService/{SendMessage,SendStreamingMessage,GetTask,ListTasks,CancelTask,SubscribeToTask,GetExtendedAgentCard}`.

Wave-1 payloads are the same JSON objects as JSON-RPC (UTF-8 octets in the
gRPC frames) until the official `specification/a2a.proto` is compiled: Lisp
peers talk to each other, other A2A gRPC implementations do not understand it
yet. The wire goes through `rpc-protocol-grpc`; `grpc-protocol` only for
`grpc-error` statuses.

Serve and call over gRPC with callers kept apart (**0.3.0**):

```lisp
(asdf:load-system "grpc-backend-http2")

;; server: each call runs as the principal :authenticate returns (NIL = anonymous)
(a2a-protocol:serve-a2a agent
  :transport (a2a-backend-grpc:grpc-a2a-listen
              :port 8443 :credentials (list :ssl :cert #p"cert.pem" :key #p"key.pem"))
  :authenticate (lambda (call)
                  (lookup-token
                   (grpc-protocol:grpc-metadata-value
                    (grpc-protocol:grpc-accept-stream-metadata call) "authorization"))))

;; client: credentials go as call metadata
(a2a-backend-grpc:make-grpc-a2a-backend
 :target "127.0.0.1:8443" :credentials :ssl
 :metadata '(:authorization "Bearer alice-token"))
```

- `:metadata` is the gRPC word for what the JSON-RPC client calls `:headers`.
- A2A errors travel as gRPC statuses (task not found = `NOT_FOUND`, …) and come
  back as the A2A conditions.
- Unary methods only: `SendStreamingMessage` / `SubscribeToTask` are not served
  over gRPC yet.

```lisp
;; same-image loopback
(let ((backend (a2a-backend-grpc:make-grpc-a2a-backend
                :agent (a2a-protocol:make-a2a-agent :name "echo"))))
  (a2a-protocol:send-message backend
                             (a2a-protocol:make-a2a-message :text "hi")))

;; remote (needs a grpc-protocol backend bound)
(a2a-backend-grpc:make-grpc-a2a-backend :target "127.0.0.1:8080")
```

Part of [cl-stack](https://github.com/egao1980/cl-stack) agent-wire
([brief](https://github.com/egao1980/cl-stack/blob/main/docs/capabilities/a2a.md)).
Tracks [#186](https://github.com/egao1980/cl-stack/issues/186).

CI: canned [`cl-repository`](https://github.com/egao1980/cl-repository)
(`test-system.yml`). Deps from `ghcr.io/egao1980/cl-systems`.

## License

MIT
