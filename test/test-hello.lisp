;;;; SPDX-License-Identifier: AGPL-3.0-or-later

(cl:in-package :cl-user)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (require :sb-bsd-sockets))

(defpackage #:hclo-test
  (:use #:cl #:hu.dwim.stefil))
(in-package #:hclo-test)

(defsuite* (test-hclo :in root-suite))

(defparameter *test-port* 17891)
(defparameter *test-port-2* 17892)
(defparameter *test-port-3* 17893)
(defparameter *test-port-4* 17894)
(defparameter *test-port-5* 17895)
(defparameter *test-port-6* 17896)
(defparameter *test-port-7* 17897)
(defparameter *test-port-8* 17898)
(defparameter *test-port-9* 17899)
(defparameter *test-port-10* 17900)
(defparameter *test-port-11* 17904)
(defparameter *test-port-12* 17905)

(defun run-curl (args)
  (multiple-value-bind (output error-output exit-code)
      (uiop:run-program (cons "curl" args) :output :string :error-output :output :ignore-error-status t)
    (declare (ignore error-output))
    (values output exit-code)))

(defun connect-and-send (port target)
  (let ((socket nil))
    (loop repeat 50
          do (setf socket (make-instance 'sb-bsd-sockets:inet-socket :type :stream :protocol :tcp))
             (handler-case
                 (progn
                   (sb-bsd-sockets:socket-connect socket #(127 0 0 1) port)
                   (return))
               (sb-bsd-sockets:socket-error ()
                 (sb-bsd-sockets:socket-close socket)
                 (setf socket nil)
                 (sleep 0.01)))
          finally (assert socket () "could not connect after retries"))
    (let ((stream (sb-bsd-sockets:socket-make-stream socket :input t :output t
                                                             :element-type 'character)))
      (format stream "GET ~a HTTP/1.1~c~cHost: default~c~cConnection: close~c~c~c~c"
              target #\Return #\Linefeed #\Return #\Linefeed #\Return #\Linefeed #\Return #\Linefeed)
      (force-output stream)
      stream)))

(defun read-response (stream)
  (with-output-to-string (out)
    (unwind-protect
        (loop for line = (read-line stream nil nil)
              while line
              do (write-line line out))
      (close stream))))

(defun http-get (port target)
  (read-response (connect-and-send port target)))

(defun get-and-disconnect (port target)
  (close (connect-and-send port target)))

(defun echo-handler (id)
  (lambda (req)
    (let ((query (hclo:request-query req)))
      (hclo:respond req 200 "OK"
                    :headers '(("Content-Type" . "text/plain"))
                    :body (if query
                              (format nil "id=~a~%query=~a~%" id query)
                              (format nil "id=~a~%" id))))))

(deftest dispatch-and-query-parsing ()
  (let* ((server (hclo:make-server))
         (host (hclo:add-host server "default" 65535)))
    (hclo:register-handler host "/" (echo-handler 42))
    (hclo:register-handler host "/other" (echo-handler 99))
    (is (zerop (hclo:listen-on server "127.0.0.1" *test-port*)))

    (sb-thread:make-thread (lambda () (hclo:run server)) :name "hclo-evloop")

    (let ((response (http-get *test-port* "/")))
      (is (search "200" response))
      (is (search "id=42" response))
      (is (not (search "query=" response))))

    (let ((response (http-get *test-port* "/other")))
      (is (search "200" response))
      (is (search "id=99" response)))

    (let ((response (http-get *test-port* "/?a=1&b=2")))
      (is (search "200" response))
      (is (search "id=42" response))
      (is (search "query=a=1&b=2" response)))))

(defvar *hold-pending* nil)

(defvar *cancelled-pending* nil)

(defun defer-handler (req)
  (let ((pending (hclo:defer-response req)))
    (hclo:complete-response pending 200 "OK" :body "deferred hello")))

(defun defer-hold-handler (req)
  (setf *hold-pending* (hclo:defer-response req)))

(defun trigger-handler (req)
  (when *hold-pending*
    (hclo:complete-response *hold-pending* 200 "OK" :body "deferred to A")
    (setf *hold-pending* nil))
  (hclo:respond req 200 "OK" :body "triggered"))

(defun defer-cancel-handler (req)
  (setf *cancelled-pending* (hclo:defer-response req)))

(defun complete-cancel-handler (req)
  (when *cancelled-pending*
    (hclo:complete-response *cancelled-pending* 200 "OK" :body "stale completion, should not crash"))
  (hclo:respond req 200 "OK" :body "triggered"))

(deftest deferred-response-basic-mechanism ()
  (let* ((server (hclo:make-server))
         (host (hclo:add-host server "default" 65535)))
    (hclo:register-handler host "/defer" #'defer-handler)
    (is (zerop (hclo:listen-on server "127.0.0.1" *test-port-2*)))
    (sb-thread:make-thread (lambda () (hclo:run server)) :name "hclo-evloop-2")

    (let ((response (http-get *test-port-2* "/defer")))
      (is (search "200" response))
      (is (search "deferred hello" response)))))

(deftest deferred-completion-reaches-waiting-client ()
  (let* ((server (hclo:make-server))
         (host (hclo:add-host server "default" 65535)))
    (hclo:register-handler host "/defer-hold" #'defer-hold-handler)
    (hclo:register-handler host "/trigger" #'trigger-handler)
    (is (zerop (hclo:listen-on server "127.0.0.1" *test-port-3*)))
    (sb-thread:make-thread (lambda () (hclo:run server)) :name "hclo-evloop-3")

    (let ((stream-a (connect-and-send *test-port-3* "/defer-hold")))
      (let ((response-b (http-get *test-port-3* "/trigger")))
        (is (search "200" response-b))
        (is (search "triggered" response-b)))

      (let ((response-a (read-response stream-a)))
        (is (search "200" response-a))
        (is (search "deferred to A" response-a))))))

(deftest completing-an-abandoned-pending-does-not-crash ()
  (let* ((server (hclo:make-server))
         (host (hclo:add-host server "default" 65535)))
    (hclo:register-handler host "/defer-cancel" #'defer-cancel-handler)
    (hclo:register-handler host "/complete-cancel" #'complete-cancel-handler)
    (is (zerop (hclo:listen-on server "127.0.0.1" *test-port-4*)))
    (sb-thread:make-thread (lambda () (hclo:run server)) :name "hclo-evloop-4")

    (get-and-disconnect *test-port-4* "/defer-cancel")
    (sleep 0.1) ; give the evloop a moment, in case anything would notice the close

    (let ((response (http-get *test-port-4* "/complete-cancel")))
      (is (search "200" response))
      (is (search "triggered" response)))))

(defun async-handler (pool)
  (lambda (req)
    (hclo:defer-async
     pool req
     (lambda ()
       (sleep 0.05) ; stand-in for a slow query -- runs on a worker thread
       "async result")
     (lambda (pending result)
       (destructuring-bind (status . value) result
         (if (eq status :ok)
             (hclo:complete-response pending 200 "OK" :body value)
             (hclo:complete-response pending 500 "Internal Server Error" :body value)))))))

(deftest worker-pool-async-round-trip ()
  (let* ((server (hclo:make-server))
         (host (hclo:add-host server "default" 65535))
         (pool (hclo:start-async-worker-pool server 2)))
    (hclo:register-handler host "/async" (async-handler pool))
    (is (zerop (hclo:listen-on server "127.0.0.1" *test-port-5*)))
    (sb-thread:make-thread (lambda () (hclo:run server)) :name "hclo-evloop-5")

    (let ((response (http-get *test-port-5* "/async")))
      (is (search "200" response))
      (is (search "async result" response)))))

(deftest worker-pool-routes-concurrent-requests-correctly ()
  (let* ((server (hclo:make-server))
         (host (hclo:add-host server "default" 65535))
         (pool (hclo:start-async-worker-pool server 4)))
    (dotimes (i 3)
      (let ((i i)) ; a fresh binding per iteration
        (hclo:register-handler
         host (format nil "/concurrent-~d" i)
         (lambda (req)
           (hclo:defer-async
            pool req
            (lambda () (sleep (* 0.01 (1+ i))) (format nil "result-~d" i))
            (lambda (pending result)
              (hclo:complete-response pending 200 "OK" :body (cdr result))))))))
    (is (zerop (hclo:listen-on server "127.0.0.1" *test-port-6*)))
    (sb-thread:make-thread (lambda () (hclo:run server)) :name "hclo-evloop-6")

    (let ((streams (loop for i from 0 below 3
                          collect (connect-and-send *test-port-6* (format nil "/concurrent-~d" i)))))
      (loop for i from 0
            for stream in streams
            do (let ((response (read-response stream)))
                 (is (search "200" response))
                 (is (search (format nil "result-~d" i) response)))))))

(deftest tls-context-bad-paths-returns-nil ()
  (is (null (hclo:make-tls-context "/nonexistent/cert.pem" "/nonexistent/key.pem"))))

(deftest tls-listener-serves-https ()
  (let* ((server (hclo:make-server))
         (host (hclo:add-host server "default" 65535))
         (cert (format nil "/tmp/hclo-test-tls-cert-~d.pem" (sb-unix:unix-getpid)))
         (key (format nil "/tmp/hclo-test-tls-key-~d.pem" (sb-unix:unix-getpid))))
    (hclo:register-handler host "/" (echo-handler 42))
    (is (zerop (hclo:listen-on server "127.0.0.1" *test-port-7*)))

    (uiop:run-program (list "openssl" "req" "-x509" "-newkey" "rsa:2048" "-nodes"
                             "-keyout" key "-out" cert "-days" "1" "-subj" "/CN=localhost")
                       :error-output nil)
    (unwind-protect
        (let ((tls-context (hclo:make-tls-context cert key)))
          (is tls-context)
          (is (zerop (hclo:listen-on-tls server "127.0.0.1" *test-port-8* tls-context)))
          (sb-thread:make-thread (lambda () (hclo:run server)) :name "hclo-evloop-7")

          (let ((response (uiop:run-program
                            (list "curl" "-sk" "--http1.1"
                                  (format nil "https://127.0.0.1:~d/" *test-port-8*))
                            :output :string)))
            (is (search "id=42" response)))

          (let ((response (http-get *test-port-7* "/")))
            (is (search "200" response))
            (is (search "id=42" response))))
      (ignore-errors (delete-file cert))
      (ignore-errors (delete-file key)))))

(deftest tls-min-version-floor-rejects-old-client ()
  (let* ((server (hclo:make-server))
         (host (hclo:add-host server "default" 65535))
         (cert (format nil "/tmp/hclo-test-tls9-cert-~d.pem" (sb-unix:unix-getpid)))
         (key (format nil "/tmp/hclo-test-tls9-key-~d.pem" (sb-unix:unix-getpid))))
    (hclo:register-handler host "/" (echo-handler 42))
    (uiop:run-program (list "openssl" "req" "-x509" "-newkey" "rsa:2048" "-nodes"
                             "-keyout" key "-out" cert "-days" "1" "-subj" "/CN=localhost")
                       :error-output nil)
    (unwind-protect
        (let ((tls-context (hclo:make-tls-context cert key :min-version :tls1.3)))
          (is tls-context)
          (is (zerop (hclo:listen-on-tls server "127.0.0.1" *test-port-9* tls-context)))
          (sb-thread:make-thread (lambda () (hclo:run server)) :name "hclo-evloop-9")

          (multiple-value-bind (response exit-code)
              (run-curl (list "-sk" "--tlsv1.2" "--tls-max" "1.2"
                              (format nil "https://127.0.0.1:~d/" *test-port-9*)))
            (declare (ignore response))
            (is (not (zerop exit-code)))))
      (ignore-errors (delete-file cert))
      (ignore-errors (delete-file key)))))

(deftest tls-cipher-suite-pins-negotiated-cipher ()
  (let* ((server (hclo:make-server))
         (host (hclo:add-host server "default" 65535))
         (cert (format nil "/tmp/hclo-test-tls10-cert-~d.pem" (sb-unix:unix-getpid)))
         (key (format nil "/tmp/hclo-test-tls10-key-~d.pem" (sb-unix:unix-getpid))))
    (hclo:register-handler host "/" (echo-handler 42))
    (uiop:run-program (list "openssl" "req" "-x509" "-newkey" "rsa:2048" "-nodes"
                             "-keyout" key "-out" cert "-days" "1" "-subj" "/CN=localhost")
                       :error-output nil)
    (unwind-protect
        (let ((tls-context (hclo:make-tls-context cert key :cipher-suite "ECDHE-RSA-AES256-GCM-SHA384")))
          (is tls-context)
          (is (zerop (hclo:listen-on-tls server "127.0.0.1" *test-port-10* tls-context)))
          (sb-thread:make-thread (lambda () (hclo:run server)) :name "hclo-evloop-10")

          (multiple-value-bind (response exit-code)
              (run-curl (list "-sk" "-v" "--tlsv1.2" "--tls-max" "1.2"
                              "--ciphers" "ECDHE-RSA-AES256-GCM-SHA384"
                              (format nil "https://127.0.0.1:~d/" *test-port-10*)))
            (is (zerop exit-code))
            (is (search "ECDHE-RSA-AES256-GCM-SHA384" response)))

          ;; a client offering only an excluded cipher must fail
          (multiple-value-bind (response exit-code)
              (run-curl (list "-sk" "--tlsv1.2" "--tls-max" "1.2"
                              "--ciphers" "ECDHE-RSA-AES128-GCM-SHA256"
                              (format nil "https://127.0.0.1:~d/" *test-port-10*)))
            (declare (ignore response))
            (is (not (zerop exit-code)))))
      (ignore-errors (delete-file cert))
      (ignore-errors (delete-file key)))))

(deftest tls-max-version-ceiling-rejects-newer-client ()
  (let* ((server (hclo:make-server))
         (host (hclo:add-host server "default" 65535))
         (cert (format nil "/tmp/hclo-test-tls12-cert-~d.pem" (sb-unix:unix-getpid)))
         (key (format nil "/tmp/hclo-test-tls12-key-~d.pem" (sb-unix:unix-getpid))))
    (hclo:register-handler host "/" (echo-handler 42))
    (uiop:run-program (list "openssl" "req" "-x509" "-newkey" "rsa:2048" "-nodes"
                             "-keyout" key "-out" cert "-days" "1" "-subj" "/CN=localhost")
                       :error-output nil)
    (unwind-protect
        (let ((tls-context (hclo:make-tls-context cert key :max-version :tls1.2)))
          (is tls-context)
          (is (zerop (hclo:listen-on-tls server "127.0.0.1" *test-port-12* tls-context)))
          (sb-thread:make-thread (lambda () (hclo:run server)) :name "hclo-evloop-12")

          (multiple-value-bind (response exit-code)
              (run-curl (list "-sk" "--tlsv1.3" "--tls-max" "1.3"
                              (format nil "https://127.0.0.1:~d/" *test-port-12*)))
            (declare (ignore response))
            (is (not (zerop exit-code)))))
      (ignore-errors (delete-file cert))
      (ignore-errors (delete-file key)))))

(deftest tls-client-ca-file-requires-client-cert ()
  (let* ((server (hclo:make-server))
         (host (hclo:add-host server "default" 65535))
         (pid (sb-unix:unix-getpid))
         (cert (format nil "/tmp/hclo-test-tls11-cert-~d.pem" pid))
         (key (format nil "/tmp/hclo-test-tls11-key-~d.pem" pid))
         (ca-cert (format nil "/tmp/hclo-test-tls11-ca-cert-~d.pem" pid))
         (ca-key (format nil "/tmp/hclo-test-tls11-ca-key-~d.pem" pid))
         (client-csr (format nil "/tmp/hclo-test-tls11-client-csr-~d.pem" pid))
         (client-cert (format nil "/tmp/hclo-test-tls11-client-cert-~d.pem" pid))
         (client-key (format nil "/tmp/hclo-test-tls11-client-key-~d.pem" pid)))
    (hclo:register-handler host "/" (echo-handler 42))
    (uiop:run-program (list "openssl" "req" "-x509" "-newkey" "rsa:2048" "-nodes"
                             "-keyout" key "-out" cert "-days" "1" "-subj" "/CN=localhost")
                       :error-output nil)
    (uiop:run-program (list "openssl" "req" "-x509" "-newkey" "rsa:2048" "-nodes"
                             "-keyout" ca-key "-out" ca-cert "-days" "1" "-subj" "/CN=test-ca")
                       :error-output nil)
    (uiop:run-program (list "openssl" "req" "-newkey" "rsa:2048" "-nodes"
                             "-keyout" client-key "-out" client-csr "-subj" "/CN=test-client")
                       :error-output nil)
    (uiop:run-program (list "openssl" "x509" "-req" "-in" client-csr
                             "-CA" ca-cert "-CAkey" ca-key "-CAcreateserial"
                             "-out" client-cert "-days" "1")
                       :error-output nil)
    (unwind-protect
        (let ((tls-context (hclo:make-tls-context cert key :client-ca-file ca-cert)))
          (is tls-context)
          (is (zerop (hclo:listen-on-tls server "127.0.0.1" *test-port-11* tls-context)))
          (sb-thread:make-thread (lambda () (hclo:run server)) :name "hclo-evloop-11")

          (multiple-value-bind (response exit-code)
              (run-curl (list "-sk" "--cert" client-cert "--key" client-key
                              (format nil "https://127.0.0.1:~d/" *test-port-11*)))
            (is (zerop exit-code))
            (is (search "id=42" response)))

          (multiple-value-bind (response exit-code)
              (run-curl (list "-sk" (format nil "https://127.0.0.1:~d/" *test-port-11*)))
            (declare (ignore response))
            (is (not (zerop exit-code)))))
      (dolist (f (list cert key ca-cert ca-key client-csr client-cert client-key
                       ;; -CAcreateserial writes ca-cert's basename + .srl
                       (format nil "/tmp/hclo-test-tls11-ca-cert-~d.srl" pid)))
        (ignore-errors (delete-file f))))))

(test-hclo)
