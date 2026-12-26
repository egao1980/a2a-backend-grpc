(defsystem "a2a-backend-grpc"
  :version "0.3.1"
  :description "gRPC / protobuf binding for a2a-protocol"
  :author "Nikolai Matiushev"
  :license "MIT"
  :depends-on ((:version "a2a-protocol" "0.8.0") (:version "rpc-protocol" "0.3.0")
               (:version "rpc-protocol-grpc" "0.3.0") (:version "grpc-protocol" "0.3.0")
               "encoding-protocol")
  :properties (:cl-repo (:ci (:with ("dissect" "http-server-backend-http2" "http2"))))
  :serial t
  :pathname "src"
  :components ((:file "package")
               (:file "backend"))
  :in-order-to ((test-op (test-op "a2a-backend-grpc/tests"))))

(defsystem "a2a-backend-grpc/tests"
  :depends-on ("a2a-backend-grpc" "grpc-protocol" (:version "rove" "0.15.1")
               (:version "rove-fixtures" "0.1.2")
               (:version "grpc-backend-http2" "0.6.0")
               "http-protocol" (:version "http-backend-async" "0.9.0") "event-backend-libuv"
               "http-backend-async/http2" "http2/server/threaded")
  :pathname "tests"
  :serial t
  :components ((:file "package")
               (:file "backend-test"))
  :perform (test-op (o c)
             (unless (symbol-call :rove :run c)
               (error "tests failed for ~A" (component-name c)))))
