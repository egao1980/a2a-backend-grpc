(in-package #:a2a-backend-grpc/tests)

(defun %agent ()
  (a2a-protocol:make-a2a-agent :name "echo"))

(defun %msg (&optional (text "hi"))
  (a2a-protocol:make-a2a-message :text text))

;;; --- local :agent loopback ------------------------------------------------

(deftest backend-class
  (ok (typep (a2a-backend-grpc:make-grpc-a2a-backend)
             'a2a-backend-grpc:grpc-a2a-backend)))

(deftest grpc-method-path
  (ok (equal "/lf.a2a.v1.A2AService/SendMessage"
             (a2a-backend-grpc:grpc-method "SendMessage"))))

(deftest local-send-get-cancel
  (let* ((agent (%agent))
         (backend (a2a-backend-grpc:make-grpc-a2a-backend :agent agent))
         (task (a2a-protocol:send-message backend (%msg "pong"))))
    (ok (eq :completed (a2a-protocol:a2a-task-state task)))
    (let ((got (a2a-protocol:get-task backend (a2a-protocol:a2a-task-id task))))
      (ok (equal (a2a-protocol:a2a-task-id task)
                 (a2a-protocol:a2a-task-id got))))
    (let ((listed (a2a-protocol:list-tasks backend :page-size 10)))
      (ok (eql 1 (getf listed :total-size))))))

(deftest local-stream
  (let* ((backend (a2a-backend-grpc:make-grpc-a2a-backend :agent (%agent)))
         (seen '())
         (result (a2a-protocol:stream-message backend (%msg "stream")
                                             :on-event (lambda (ev)
                                                         (push ev seen)))))
    (ok (typep result 'a2a-protocol:a2a-stream-result))
    (ok (= 3 (length (a2a-protocol:a2a-stream-events result))))
    (ok (= 3 (length seen)))))

(deftest local-card
  (let* ((agent (%agent))
         (backend (a2a-backend-grpc:make-grpc-a2a-backend :agent agent))
         (card (a2a-protocol:fetch-agent-card backend "unused")))
    (ok (equal "echo" (a2a-protocol:agent-card-name card)))))

(deftest missing-remote-errors
  (ok (signals (a2a-protocol:send-message
                (a2a-backend-grpc:make-grpc-a2a-backend)
                (%msg "x"))
               'a2a-protocol:a2a-error)))

;;; --- remote via mock grpc-protocol ----------------------------------------

(defclass loopback-backend (grpc-protocol:grpc-backend)
  ((agent :initarg :agent :accessor loopback-agent)))

(defclass loopback-channel (grpc-protocol:grpc-channel) ())

(defclass loopback-stream (grpc-protocol:grpc-stream)
  ((inbox :initarg :inbox :initform nil :accessor loopback-inbox)))

(defun %short-method (path)
  (let ((slash (position #\/ path :from-end t)))
    (if slash (subseq path (1+ slash)) path)))

(defmethod grpc-protocol:backend-grpc-connect ((backend loopback-backend) target
                                               &key credentials metadata)
  (make-instance 'loopback-channel
                 :target target
                 :backend backend
                 :credentials credentials
                 :metadata metadata))

(defmethod grpc-protocol:backend-grpc-call ((channel loopback-channel) method request
                                            &key timeout metadata)
  (declare (ignore timeout metadata))
  (let ((result (a2a-protocol:dispatch-a2a-method
                 (loopback-agent (grpc-protocol:grpc-channel-backend channel))
                 (%short-method method)
                 request
                 :protocol-version "1.0")))
    (if (typep result 'a2a-protocol:a2a-stream-result)
        (a2a-protocol:a2a-stream-events result)
        result)))

(defmethod grpc-protocol:backend-grpc-stream ((channel loopback-channel) method
                                              &key metadata)
  (declare (ignore metadata))
  (make-instance 'loopback-stream :channel channel :method method :inbox nil))

(defmethod grpc-protocol:grpc-send ((stream loopback-stream) message &key)
  (let* ((channel (grpc-protocol:grpc-stream-channel stream))
         (agent (loopback-agent (grpc-protocol:grpc-channel-backend channel)))
         (result (a2a-protocol:dispatch-a2a-method
                  agent
                  (%short-method (grpc-protocol:grpc-stream-method stream))
                  message
                  :protocol-version "1.0"))
         (events (if (typep result 'a2a-protocol:a2a-stream-result)
                     (a2a-protocol:a2a-stream-events result)
                     (list result))))
    (setf (loopback-inbox stream) (append (loopback-inbox stream) events))
    message))

(defmethod grpc-protocol:grpc-recv ((stream loopback-stream) &key timeout)
  (declare (ignore timeout))
  (or (pop (loopback-inbox stream)) :eof))

(defmethod grpc-protocol:grpc-close ((object t) &key)
  object)

(deftest remote-stream-via-rpc-protocol-grpc
  (let* ((grpc (make-instance 'loopback-backend :agent (%agent)))
         (backend (a2a-backend-grpc:make-grpc-a2a-backend
                   :target "localhost:1"
                   :backend grpc))
         (result (a2a-protocol:stream-message backend (%msg "s"))))
    (ok (>= (length (a2a-protocol:a2a-stream-events result)) 1))))

;;; #7: serve-a2a over gRPC with :authenticate; clients send credentials as
;;; call metadata. Live loopback: grpc-backend-http2 server, the stack's client
;;; (http-backend-async × libuv).

(defun %bearer-principal (call)
  "Test authenticator: the token after Bearer in authorization, NIL without one."
  (let ((auth (grpc-protocol:grpc-metadata-value
               (grpc-protocol:grpc-accept-stream-metadata call) "authorization")))
    (and auth (> (length auth) 7) (subseq auth 7))))

(defun %input-required-agent ()
  (let ((agent (a2a-protocol:make-a2a-agent
                :name "held"
                :extended-card (a2a-protocol:make-agent-card :name "private")
                :handler (lambda (agent message task &key)
                           (declare (ignore agent message))
                           (setf (a2a-protocol:a2a-task-state task) :input-required)
                           task))))
    (setf (a2a-protocol:agent-card-capabilities (a2a-protocol:a2a-agent-card agent))
          '(:streaming t :push-notifications nil :extended-agent-card t))
    agent))

(defun %tls-file (name)
  (merge-pathnames (concatenate 'string "tests/tls/" name)
                   (asdf:system-source-directory "a2a-backend-grpc")))

(defvar *http* nil)

(defun %loopback-http ()
  (or *http*
      (let ((eb (event-backend-libuv:make-libuv-backend)))
        (setf http-backend-async:*event-backend-maker* (lambda () eb))
        (http-backend-async:ensure-http2)
        (setf *http* (http-backend-async:make-async-backend)))))

(defun %client (port who)
  (let ((http (%loopback-http)))
    (a2a-backend-grpc:make-grpc-a2a-backend
     :target (format nil "127.0.0.1:~d" port)
     :credentials :ssl
     :backend (grpc-backend-http2:make-http2-grpc-backend)
     :metadata (list* :http-backend http
                      :http-client (http-protocol:make-http-client
                                    http :http-version :http/2 :verify nil)
                      (and who (list :authorization (format nil "Bearer ~a" who)))))))

(defmacro with-a2a-grpc-server ((port agent &rest options) &body body)
  (let ((stop (gensym "STOP")) (server (gensym "SERVER")))
    `(multiple-value-bind (,stop ,server)
         (a2a-protocol:serve-a2a ,agent
                                 :transport (a2a-backend-grpc:grpc-a2a-listen
                                             :port 0
                                             :backend (grpc-backend-http2:make-http2-grpc-backend)
                                             :credentials (list :ssl :cert (%tls-file "cert.pem")
                                                                :key (%tls-file "key.pem")))
                                 ,@options)
       (unwind-protect
            (let ((,port (grpc-protocol:grpc-server-port ,server)))
              ,@body)
         (funcall ,stop)))))

(defun %not-found-p (thunk)
  (handler-case (progn (funcall thunk) nil)
    (a2a-protocol:a2a-task-not-found () t)))

(defun %task-ids (backend)
  (map 'list (lambda (task) (gethash "id" task))
       (gethash "tasks" (a2a-protocol:list-tasks backend))))

(defun %send (backend text)
  (a2a-protocol:a2a-task-id
   (a2a-protocol:send-message backend (a2a-protocol:make-a2a-message :text text))))

(deftest live-tasks-are-scoped-to-the-caller
  (with-a2a-grpc-server (port (%input-required-agent) :authenticate #'%bearer-principal)
    (let* ((alice (%client port "alice"))
           (bob (%client port "bob"))
           (anon (%client port nil))
           (a-id (%send alice "A"))
           (b-id (%send bob "B"))
           (n-id (%send anon "anonymous")))
      (ok (equal (list a-id) (%task-ids alice)))
      (ok (equal (list b-id) (%task-ids bob)))
      (ok (equal (list n-id) (%task-ids anon)) "no credentials: only anonymous tasks")
      (ok (%not-found-p (lambda () (a2a-protocol:get-task bob a-id))))
      (ok (%not-found-p (lambda () (a2a-protocol:cancel-task bob a-id))))
      (ok (%not-found-p (lambda () (a2a-protocol:get-task anon a-id))))
      (ok (%not-found-p (lambda () (a2a-protocol:get-task alice n-id))))
      (ok (equal a-id (a2a-protocol:a2a-task-id (a2a-protocol:get-task alice a-id))))
      (ok (eq :canceled (a2a-protocol:a2a-task-state (a2a-protocol:cancel-task alice a-id))))
      (testing "the extended card needs an authenticated caller"
        (ok (equal "private"
                   (a2a-protocol:agent-card-name
                    (a2a-protocol:fetch-agent-card (%client port "alice") "unused"))))
        (ok (signals (a2a-protocol:fetch-agent-card (%client port nil) "unused")
                     'a2a-protocol:a2a-error))))))

(deftest live-without-authenticate-every-caller-is-anonymous
  (with-a2a-grpc-server (port (%input-required-agent))
    (let ((a-id (%send (%client port "alice") "A")))
      (ok (equal (list a-id) (%task-ids (%client port "bob")))
          "metadata alone proves nothing: both are the anonymous caller"))))
