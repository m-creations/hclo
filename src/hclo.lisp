;;;; SPDX-License-Identifier: AGPL-3.0-or-later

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

(defun request-body (req)
  (%hclo-str (hclo-ffi.accessors:hclo-request-t.body.base req)
             (hclo-ffi.accessors:hclo-request-t.body.len req)))

(defun %octets (string-or-octets)
  (etypecase string-or-octets
    (null #())
    (string (sb-ext:string-to-octets string-or-octets :external-format :utf-8))
    ((array (unsigned-byte 8)) string-or-octets)))

(defun %alloc-octets (octets)
  (if (zerop (length octets))
      (cffi:foreign-alloc :uint8 :count 1)
      (cffi:foreign-alloc :uint8 :count (length octets) :initial-contents octets)))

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

(defun run (server)
  (hclo-ffi.functions:hclo-run server))
