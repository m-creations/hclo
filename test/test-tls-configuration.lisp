;;; SPDX-FileCopyrightText: © 2023 m-creations GmbH
;;; SPDX-License-Identifier: AGPL-3.0-or-later

(cl:in-package :cl-user)

(in-package #:hclo-test)

(deftest tls-min-version-floor-rejects-old-client ()
  (let* ((server (hclo:make-server))
         (host (hclo:add-host server "default" 65535))
         (cert (format nil "/tmp/hclo-test-tls-minver-cert-~d.pem" (sb-unix:unix-getpid)))
         (key (format nil "/tmp/hclo-test-tls-minver-key-~d.pem" (sb-unix:unix-getpid))))
    (hclo:register-handler host "/" (echo-handler 42))
    (uiop:run-program (list "openssl" "req" "-x509" "-newkey" "rsa:2048" "-nodes"
                             "-keyout" key "-out" cert "-days" "1" "-subj" "/CN=localhost")
                       :error-output nil)
    (unwind-protect
        (let ((tls-context (hclo:make-tls-context cert key :min-version :tls1.3)))
          (is tls-context)
          (is (zerop (hclo:listen-on-tls server "127.0.0.1" *tls-min-version-port* tls-context)))
          (sb-thread:make-thread (lambda () (hclo:run server)) :name "hclo-evloop-tls-min-version")

          (multiple-value-bind (response exit-code)
              (run-curl (list "-sk" "--tlsv1.2" "--tls-max" "1.2"
                              (format nil "https://127.0.0.1:~d/" *tls-min-version-port*)))
            (declare (ignore response))
            (is (not (zerop exit-code)))))
      (ignore-errors (delete-file cert))
      (ignore-errors (delete-file key)))))

(deftest tls-cipher-suite-pins-negotiated-cipher ()
  (let* ((server (hclo:make-server))
         (host (hclo:add-host server "default" 65535))
         (cert (format nil "/tmp/hclo-test-tls-cipher-cert-~d.pem" (sb-unix:unix-getpid)))
         (key (format nil "/tmp/hclo-test-tls-cipher-key-~d.pem" (sb-unix:unix-getpid))))
    (hclo:register-handler host "/" (echo-handler 42))
    (uiop:run-program (list "openssl" "req" "-x509" "-newkey" "rsa:2048" "-nodes"
                             "-keyout" key "-out" cert "-days" "1" "-subj" "/CN=localhost")
                       :error-output nil)
    (unwind-protect
        (let ((tls-context (hclo:make-tls-context cert key :cipher-suite "ECDHE-RSA-AES256-GCM-SHA384")))
          (is tls-context)
          (is (zerop (hclo:listen-on-tls server "127.0.0.1" *tls-cipher-suite-port* tls-context)))
          (sb-thread:make-thread (lambda () (hclo:run server)) :name "hclo-evloop-tls-cipher-suite")

          (multiple-value-bind (response exit-code)
              (run-curl (list "-sk" "-v" "--tlsv1.2" "--tls-max" "1.2"
                              "--ciphers" "ECDHE-RSA-AES256-GCM-SHA384"
                              (format nil "https://127.0.0.1:~d/" *tls-cipher-suite-port*)))
            (is (zerop exit-code))
            (is (search "ECDHE-RSA-AES256-GCM-SHA384" response)))

          ;; a client offering only an excluded cipher must fail
          (multiple-value-bind (response exit-code)
              (run-curl (list "-sk" "--tlsv1.2" "--tls-max" "1.2"
                              "--ciphers" "ECDHE-RSA-AES128-GCM-SHA256"
                              (format nil "https://127.0.0.1:~d/" *tls-cipher-suite-port*)))
            (declare (ignore response))
            (is (not (zerop exit-code)))))
      (ignore-errors (delete-file cert))
      (ignore-errors (delete-file key)))))

(deftest tls-max-version-ceiling-rejects-newer-client ()
  (let* ((server (hclo:make-server))
         (host (hclo:add-host server "default" 65535))
         (cert (format nil "/tmp/hclo-test-tls-maxver-cert-~d.pem" (sb-unix:unix-getpid)))
         (key (format nil "/tmp/hclo-test-tls-maxver-key-~d.pem" (sb-unix:unix-getpid))))
    (hclo:register-handler host "/" (echo-handler 42))
    (uiop:run-program (list "openssl" "req" "-x509" "-newkey" "rsa:2048" "-nodes"
                             "-keyout" key "-out" cert "-days" "1" "-subj" "/CN=localhost")
                       :error-output nil)
    (unwind-protect
        (let ((tls-context (hclo:make-tls-context cert key :max-version :tls1.2)))
          (is tls-context)
          (is (zerop (hclo:listen-on-tls server "127.0.0.1" *tls-max-version-port* tls-context)))
          (sb-thread:make-thread (lambda () (hclo:run server)) :name "hclo-evloop-tls-max-version")

          (multiple-value-bind (response exit-code)
              (run-curl (list "-sk" "--tlsv1.3" "--tls-max" "1.3"
                              (format nil "https://127.0.0.1:~d/" *tls-max-version-port*)))
            (declare (ignore response))
            (is (not (zerop exit-code)))))
      (ignore-errors (delete-file cert))
      (ignore-errors (delete-file key)))))

(deftest tls-client-ca-file-requires-client-cert ()
  (let* ((server (hclo:make-server))
         (host (hclo:add-host server "default" 65535))
         (pid (sb-unix:unix-getpid))
         (cert (format nil "/tmp/hclo-test-tls-mtls-cert-~d.pem" pid))
         (key (format nil "/tmp/hclo-test-tls-mtls-key-~d.pem" pid))
         (ca-cert (format nil "/tmp/hclo-test-tls-mtls-ca-cert-~d.pem" pid))
         (ca-key (format nil "/tmp/hclo-test-tls-mtls-ca-key-~d.pem" pid))
         (client-csr (format nil "/tmp/hclo-test-tls-mtls-client-csr-~d.pem" pid))
         (client-cert (format nil "/tmp/hclo-test-tls-mtls-client-cert-~d.pem" pid))
         (client-key (format nil "/tmp/hclo-test-tls-mtls-client-key-~d.pem" pid)))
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
          (is (zerop (hclo:listen-on-tls server "127.0.0.1" *tls-client-ca-file-port* tls-context)))
          (sb-thread:make-thread (lambda () (hclo:run server)) :name "hclo-evloop-tls-client-ca-file")

          (multiple-value-bind (response exit-code)
              (run-curl (list "-sk" "--cert" client-cert "--key" client-key
                              (format nil "https://127.0.0.1:~d/" *tls-client-ca-file-port*)))
            (is (zerop exit-code))
            (is (search "id=42" response)))

          (multiple-value-bind (response exit-code)
              (run-curl (list "-sk" (format nil "https://127.0.0.1:~d/" *tls-client-ca-file-port*)))
            (declare (ignore response))
            (is (not (zerop exit-code)))))
      (dolist (f (list cert key ca-cert ca-key client-csr client-cert client-key
                       ;; -CAcreateserial writes ca-cert's basename + .srl
                       (format nil "/tmp/hclo-test-tls-mtls-ca-cert-~d.srl" pid)))
        (ignore-errors (delete-file f))))))
