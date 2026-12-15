;;; SPDX-FileCopyrightText: © 2023 m-creations GmbH
;;; SPDX-License-Identifier: AGPL-3.0-or-later

(cl:in-package :hclo)

(defvar *handlers* (make-array 16 :adjustable t :fill-pointer 0))

(defun %wrap-request (req-pointer)
  (autowrap:wrap-pointer req-pointer 'hclo-ffi:hclo-request-t))

(autowrap:defcallback trampoline :void ((req :pointer) (handler-id :long-long))
  (handler-case
      (funcall (aref *handlers* handler-id) (%wrap-request req))
    (error (e)
      (respond (%wrap-request req) 500 "Internal Server Error"
               :body (princ-to-string e)))))

(defun register-handler (hostconf path fn)
  (vector-push-extend fn *handlers*)
  (hclo-ffi.functions:hclo-register-path hostconf path (autowrap:callback 'trampoline)
                                          (1- (fill-pointer *handlers*))))

(defun %hclo-str (base len)
  (if (cffi:null-pointer-p base)
      nil
      (cffi:foreign-string-to-lisp base :count len :encoding :utf-8)))

(defun request-method (req)
  (%hclo-str (hclo-ffi.accessors:hclo-request-t.method.base req)
             (hclo-ffi.accessors:hclo-request-t.method.len req)))

(defun request-path (req)
  (%hclo-str (hclo-ffi.accessors:hclo-request-t.path.base req)
             (hclo-ffi.accessors:hclo-request-t.path.len req)))

(defun request-query (req)
  (%hclo-str (hclo-ffi.accessors:hclo-request-t.query.base req)
             (hclo-ffi.accessors:hclo-request-t.query.len req)))

(cffi:defcfun ("hclo_request_find_header" %request-find-header) :pointer
  (req :pointer) (name :string) (len :pointer))

(defun request-header (req name)
  (cffi:with-foreign-object (len :size)
    (let ((p (%request-find-header (autowrap:ptr req)
                                   (string-downcase name) len)))
      (unless (cffi:null-pointer-p p)
        (cffi:foreign-string-to-lisp
         p :count (cffi:mem-ref len :size))))))

(defun request-body (req)
  (%hclo-str (hclo-ffi.accessors:hclo-request-t.body.base req)
             (hclo-ffi.accessors:hclo-request-t.body.len req)))

(defun request-body-octets (req)
  (let ((base (hclo-ffi.accessors:hclo-request-t.body.base req))
        (len (hclo-ffi.accessors:hclo-request-t.body.len req)))
    (unless (or (cffi:null-pointer-p base) (zerop len))
      (let ((octets (make-array len :element-type '(unsigned-byte 8))))
        ;; block copy
        (sb-sys:with-pinned-objects (octets)
          (sb-kernel:system-area-ub8-copy
           (sb-sys:int-sap (cffi:pointer-address base)) 0
           (sb-sys:vector-sap octets) 0 len))
        octets))))

(defun %octets (string-or-octets)
  (etypecase string-or-octets
    (null #())
    (string (sb-ext:string-to-octets string-or-octets :external-format :utf-8))
    ((array (unsigned-byte 8)) string-or-octets)))

(defun %alloc-octets (octets)
  (if (zerop (length octets))
      (cffi:foreign-alloc :uint8 :count 1)
      (let* ((n (length octets))
             (simple (coerce octets '(simple-array (unsigned-byte 8) (*))))
             (ptr (cffi:foreign-alloc :uint8 :count n)))
        ;; block copy
        (sb-sys:with-pinned-objects (simple)
          (sb-kernel:system-area-ub8-copy
           (sb-sys:vector-sap simple) 0
           (sb-sys:int-sap (cffi:pointer-address ptr)) 0 n))
        ptr)))

(defun %call-with-response-args (headers body thunk)
  (let* ((body-octets (%octets body))
         (nheaders (length headers))
         (freeing '()))
    (unwind-protect
        (autowrap:with-alloc (c-headers 'hclo-ffi:hclo-header-t (max nheaders 1))
          (loop for (name . value) in headers
                for i from 0
                for h = (autowrap:c-aref c-headers i 'hclo-ffi:hclo-header-t)
                for name-octets = (%octets name)
                for value-octets = (%octets value)
                for name-ptr = (%alloc-octets name-octets)
                for value-ptr = (%alloc-octets value-octets)
                do (push name-ptr freeing)
                   (push value-ptr freeing)
                   (setf (hclo-ffi.accessors:hclo-header-t.name.base h) name-ptr
                         (hclo-ffi.accessors:hclo-header-t.name.len h) (length name-octets)
                         (hclo-ffi.accessors:hclo-header-t.value.base h) value-ptr
                         (hclo-ffi.accessors:hclo-header-t.value.len h) (length value-octets)))
          (let ((body-ptr (%alloc-octets body-octets)))
            (push body-ptr freeing)
            (funcall thunk c-headers nheaders body-ptr (length body-octets))))
      (dolist (p freeing) (cffi:foreign-free p)))))

(defun respond (req status reason &key headers body)
  (%call-with-response-args
   headers body
   (lambda (c-headers nheaders body-ptr body-len)
     (hclo-ffi.functions:hclo-respond req status reason c-headers nheaders body-ptr body-len))))

(defun defer-response (req)
  (hclo-ffi.functions:hclo-defer-response req))

(defun complete-response (pending status reason &key headers body)
  (%call-with-response-args
   headers body
   (lambda (c-headers nheaders body-ptr body-len)
     (hclo-ffi.functions:hclo-complete-response pending status reason c-headers nheaders body-ptr body-len))))

(defun make-server ()
  (hclo-ffi.functions:hclo-server-create))

(defun add-host (server hostname port)
  (hclo-ffi.functions:hclo-add-host server hostname port))

(defun listen-on (server address port)
  (hclo-ffi.functions:hclo-listen server address port))

(defparameter *tls-versions*
  '((:tls1.2 . #x0303) (:tls1.3 . #x0304)))

(defun %tls-version (keyword)
  (if keyword
      (or (cdr (assoc keyword *tls-versions*))
          (error "Unknown TLS version ~s, expected one of ~s" keyword (mapcar #'car *tls-versions*)))
      0))

(defun make-tls-context (cert-chain-file private-key-file
                          &key min-version max-version cipher-suite cipher-suite-tls1.3
                            server-cipher-preference client-ca-file)
  (let ((freeing '()))
    (flet ((%str (s) (if s (let ((p (cffi:foreign-string-alloc s))) (push p freeing) p) (cffi:null-pointer))))
      (unwind-protect
          (autowrap:with-alloc (config 'hclo-ffi:hclo-tls-config-t)
            (setf (hclo-ffi.accessors:hclo-tls-config-t.cert-chain-file config) (%str cert-chain-file)
                  (hclo-ffi.accessors:hclo-tls-config-t.private-key-file config) (%str private-key-file)
                  (hclo-ffi.accessors:hclo-tls-config-t.min-version config) (%tls-version min-version)
                  (hclo-ffi.accessors:hclo-tls-config-t.max-version config) (%tls-version max-version)
                  (hclo-ffi.accessors:hclo-tls-config-t.cipher-suite config) (%str cipher-suite)
                  (hclo-ffi.accessors:hclo-tls-config-t.cipher-suite-tls1-3 config) (%str cipher-suite-tls1.3)
                  (hclo-ffi.accessors:hclo-tls-config-t.server-cipher-preference config) (if server-cipher-preference 1 0)
                  (hclo-ffi.accessors:hclo-tls-config-t.client-ca-file config) (%str client-ca-file))
            (let ((ctx (hclo-ffi.functions:hclo-tls-ctx-create config)))
              (unless (cffi:null-pointer-p (autowrap:ptr ctx))
                ctx)))
        (dolist (p freeing) (cffi:foreign-string-free p))))))

(defun listen-on-tls (server address port tls-context)
  (hclo-ffi.functions:hclo-listen-tls server address port tls-context))

(defun listen-on-quic (server address port tls-context)
  (hclo-ffi.functions:hclo-listen-quic server address port tls-context))

(defun run (server)
  (hclo-ffi.functions:hclo-run server))

(defvar *wakeup-handlers* (make-array 4 :adjustable t :fill-pointer 0))

(autowrap:defcallback wakeup-trampoline :void ((handler-id :long-long))
  (handler-case
      (funcall (aref *wakeup-handlers* handler-id))
    (error (e)
      (warn "hclo wakeup handler signaled ~a" e))))

(defun create-wakeup (server fn)
  (vector-push-extend fn *wakeup-handlers*)
  (hclo-ffi.functions:hclo-create-wakeup server (autowrap:callback 'wakeup-trampoline)
                                          (1- (fill-pointer *wakeup-handlers*))))

(defun %signal-wakeup (fd)
  (cffi:with-foreign-object (buf :uint64)
    (setf (cffi:mem-ref buf :uint64) 1)
    (cffi:foreign-funcall "write" :int fd :pointer buf :unsigned-long 8 :long)))

(defstruct (%worker-pool (:conc-name %pool-))
  (jobs '())
  (jobs-tail nil)
  (lock (sb-thread:make-mutex :name "hclo-worker-pool-jobs"))
  (cvar (sb-thread:make-waitqueue :name "hclo-worker-pool-jobs"))
  (shutdown-p nil)
  (threads '()))

(defun %pool-loop (pool)
  (loop
    (let (job)
      (sb-thread:with-mutex ((%pool-lock pool))
        (loop until (or (%pool-jobs pool) (%pool-shutdown-p pool))
              do (sb-thread:condition-wait (%pool-cvar pool) (%pool-lock pool)))
        (when (%pool-shutdown-p pool)
          (return-from %pool-loop))
        (setf job (pop (%pool-jobs pool)))
        (unless (%pool-jobs pool)
          (setf (%pool-jobs-tail pool) nil)))
      (destructuring-bind (id . thunk) job
        (%enqueue-result id (handler-case (cons :ok (funcall thunk))
                              (error (e) (cons :error (princ-to-string e)))))))))

(defun make-worker-pool (n)
  (let ((pool (make-%worker-pool)))
    (setf (%pool-threads pool)
          (loop repeat n
                collect (sb-thread:make-thread (lambda () (%pool-loop pool)) :name "hclo-worker")))
    pool))

(defun %submit-job (pool id thunk)
  (sb-thread:with-mutex ((%pool-lock pool))
    (let ((cell (list (cons id thunk))))
      (if (%pool-jobs-tail pool)
          (setf (cdr (%pool-jobs-tail pool)) cell)
          (setf (%pool-jobs pool) cell))
      (setf (%pool-jobs-tail pool) cell))
    (sb-thread:condition-notify (%pool-cvar pool))))

(defvar *pending-table* (make-hash-table))

(defvar *next-request-id* 0)

(defvar *async-queue* '())
(defvar *async-queue-lock* (sb-thread:make-mutex :name "hclo-async-queue"))
(defvar *async-wakeup-fd* nil)

(defun %enqueue-result (id result)
  (sb-thread:with-mutex (*async-queue-lock*)
    (push (cons id result) *async-queue*))
  (%signal-wakeup *async-wakeup-fd*))

(defun %drain-async-queue ()
  (loop
    (let ((batch (sb-thread:with-mutex (*async-queue-lock*)
                   (shiftf *async-queue* '()))))
      (when (null batch)
        (return))
      (dolist (item (nreverse batch))
        (destructuring-bind (id . result) item
          (let ((entry (gethash id *pending-table*)))
            (when entry
              (remhash id *pending-table*)
              (destructuring-bind (pending . completion-fn) entry
                (handler-case (funcall completion-fn pending result)
                  (error (e) (warn "hclo async completion signaled ~a" e)))))))))))

(autowrap:defcallback cancel-trampoline :void ((id :long-long))
  (remhash id *pending-table*))

(defun start-async-worker-pool (server n)
  (setf *async-wakeup-fd* (create-wakeup server #'%drain-async-queue))
  (make-worker-pool n))

(defun defer-async (pool req worker-fn completion-fn)
  (let* ((id (incf *next-request-id*))
         (pending (defer-response req)))
    (setf (gethash id *pending-table*) (cons pending completion-fn))
    (hclo-ffi.functions:hclo-pending-on-cancel pending (autowrap:callback 'cancel-trampoline) id)
    (%submit-job pool id worker-fn)
    pending))

(cffi:defcfun ("hclo_stream_send" %stream-send) :int
  (pending :pointer) (status :int) (reason :string)
  (headers :pointer) (nheaders :size)
  (body :pointer) (body-len :size))

(cffi:defcfun ("hclo_stream_close" %stream-close) :void
  (pending :pointer))

(defstruct (response-stream (:constructor %make-response-stream))
  pending
  close-id
  (open t))

(defvar *stream-close-table* (make-hash-table))

(defvar *next-stream-id* 0)

(autowrap:defcallback stream-close-trampoline :void ((id :long-long))
  (let ((entry (gethash id *stream-close-table*)))
    (remhash id *stream-close-table*)
    (when entry
      (destructuring-bind (stream . on-close) entry
        (setf (response-stream-open stream) nil)
        (when on-close
          (handler-case (funcall on-close)
            (error (e) (warn "hclo stream on-close handler signaled ~a" e))))))))

(defun start-stream (req &key (status 200) (reason "OK") headers on-close)
  "Defer REQ and send STATUS/REASON/HEADERS as the head of a
streaming response. Returns a response-stream for stream-send and
stream-close. ON-CLOSE, if given, runs on the event-loop thread when
the client disconnects before the stream is closed. Event-loop
thread only."
  (let* ((pending (defer-response req))
         (stream (%make-response-stream :pending pending))
         (id (incf *next-stream-id*)))
    (setf (response-stream-close-id stream) id
          (gethash id *stream-close-table*) (cons stream on-close))
    (hclo-ffi.functions:hclo-pending-on-cancel
     pending (autowrap:callback 'stream-close-trampoline) id)
    (%call-with-response-args
     headers nil
     (lambda (c-headers nheaders body-ptr body-len)
       (declare (ignore body-ptr body-len))
       (%stream-send (autowrap:ptr pending) status reason
                     (autowrap:ptr c-headers) nheaders
                     (cffi:null-pointer) 0)))
    stream))

(defun stream-send (stream body)
  "Append BODY (a string or octet vector) to STREAM. Returns true
while the stream accepts data, nil once the client is gone.
Event-loop thread only."
  (when (response-stream-open stream)
    (let* ((octets (%octets body))
           (ptr (%alloc-octets octets)))
      (unwind-protect
          (zerop (%stream-send (autowrap:ptr (response-stream-pending stream))
                               0 "" (cffi:null-pointer) 0
                               ptr (length octets)))
        (cffi:foreign-free ptr)))))

(defun stream-close (stream)
  "End STREAM once its queued chunks are written. The on-close
callback is dropped, not called. Event-loop thread only."
  (remhash (response-stream-close-id stream) *stream-close-table*)
  (when (response-stream-open stream)
    (setf (response-stream-open stream) nil)
    (%stream-close (autowrap:ptr (response-stream-pending stream)))))

(cffi:defcfun ("hclo_http_request" %http-request) :int
  (method :string) (url :string)
  (headers :pointer) (nheaders :size)
  (body :pointer) (body-len :size)
  (timeout-ms :int)
  (status :pointer)
  (body-out :pointer) (body-cap :size) (body-len-out :pointer))

(defparameter *http-status-explanations*
  '((-1 . "the HTTP client failed internally")
    (-2 . "the response did not fit the supplied buffer")
    (-3 . "an argument was missing or nonsensical")
    (-4 . "the URL could not be parsed")
    (-5 . "could not connect -- name resolution, TCP, or the TLS handshake")
    (-6 . "the request timed out")
    (-7 . "the connection broke after it was established")))

(define-condition http-error (error)
  ((status :initarg :status :reader http-error-status)
   (url :initarg :url :reader http-error-url))
  (:report (lambda (condition stream)
             (format stream "request to ~a failed: ~a"
                     (http-error-url condition)
                     (or (cdr (assoc (http-error-status condition)
                                     *http-status-explanations*))
                         (format nil "unknown status ~a"
                                 (http-error-status condition)))))))

(defparameter *http-default-response-limit* (* 8 1024 1024))

(defun http-request (url &key (method "GET") headers body
                              (timeout 30000)
                              (limit *http-default-response-limit*))
  (%call-with-response-args
   headers body
   (lambda (c-headers nheaders body-ptr body-len)
     (let ((capacity (min 65536 limit)))
       (loop
         (cffi:with-foreign-objects ((status :int) (written :size))
           (setf (cffi:mem-ref written :size) 0)
           (let* ((buffer (cffi:foreign-alloc :uint8 :count (max 1 capacity)))
                  (rc (unwind-protect
                           (%http-request method url
                                          (autowrap:ptr c-headers) nheaders
                                          body-ptr body-len
                                          timeout status
                                          buffer capacity written)
                        nil))
                  (needed (cffi:mem-ref written :size)))
             (unwind-protect
                  (cond
                    ((zerop rc)
                     (return (values (cffi:mem-ref status :int)
                                     (%foreign-octets buffer needed))))
                    ;; -2: the shim reports the size it needs; grow once and ask again
                    ((and (= rc -2) (> needed capacity) (<= needed limit))
                     (setf capacity needed))
                    ((= rc -2)
                     (error 'http-error :status rc :url url))
                    (t (error 'http-error :status rc :url url)))
               (cffi:foreign-free buffer)))))))))

(defun %foreign-octets (pointer length)
  (let ((result (make-array length :element-type '(unsigned-byte 8))))
    (dotimes (i length result)
      (setf (aref result i) (cffi:mem-aref pointer :uint8 i)))))
