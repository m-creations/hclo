;;; SPDX-FileCopyrightText: © 2023 m-creations GmbH
;;; SPDX-License-Identifier: AGPL-3.0-or-later

(cl:in-package :cl-user)

(in-package #:hclo-test)

(deftest tls-context-bad-paths-returns-nil ()
  (is (null (hclo:make-tls-context "/nonexistent/cert.pem" "/nonexistent/key.pem"))))

(deftest tls-listener-serves-https ()
  (let* ((server (hclo:make-server))
         (host (hclo:add-host server "default" 65535))
         (cert (format nil "/tmp/hclo-test-tls-listener-cert-~d.pem" (sb-unix:unix-getpid)))
         (key (format nil "/tmp/hclo-test-tls-listener-key-~d.pem" (sb-unix:unix-getpid))))
    (hclo:register-handler host "/" (echo-handler 42))
    (is (zerop (hclo:listen-on server "127.0.0.1" *tls-listener-plain-port*)))

    (uiop:run-program (list "openssl" "req" "-x509" "-newkey" "rsa:2048" "-nodes"
                             "-keyout" key "-out" cert "-days" "1" "-subj" "/CN=localhost")
                       :error-output nil)
    (unwind-protect
        (let ((tls-context (hclo:make-tls-context cert key)))
          (is tls-context)
          (is (zerop (hclo:listen-on-tls server "127.0.0.1" *tls-listener-tls-port* tls-context)))
          (sb-thread:make-thread (lambda () (hclo:run server)) :name "hclo-evloop-tls-listener")

          (let ((response (uiop:run-program
                            (list "curl" "-sk" "--http1.1"
                                  (format nil "https://127.0.0.1:~d/" *tls-listener-tls-port*))
                            :output :string)))
            (is (search "id=42" response)))

          (let ((response (http-get *tls-listener-plain-port* "/")))
            (is (search "200" response))
            (is (search "id=42" response))))
      (ignore-errors (delete-file cert))
      (ignore-errors (delete-file key)))))

(deftest tls-listener-negotiates-http2-with-mixed-case-headers ()
  (let* ((server (hclo:make-server))
         (host (hclo:add-host server "default" 65535))
         (cert (format nil "/tmp/hclo-test-tls-http2-cert-~d.pem" (sb-unix:unix-getpid)))
         (key (format nil "/tmp/hclo-test-tls-http2-key-~d.pem" (sb-unix:unix-getpid))))
    (hclo:register-handler
     host "/"
     (lambda (req)
       (hclo:respond req 200 "OK"
                     :headers '(("Content-Type" . "text/plain")
                                ("X-Custom-Foo" . "bar"))
                     :body (format nil "id=99~%"))))
    (uiop:run-program (list "openssl" "req" "-x509" "-newkey" "rsa:2048" "-nodes"
                             "-keyout" key "-out" cert "-days" "1" "-subj" "/CN=localhost")
                       :error-output nil)
    (unwind-protect
        (let ((tls-context (hclo:make-tls-context cert key)))
          (is tls-context)
          (is (zerop (hclo:listen-on-tls server "127.0.0.1" *tls-listener-http2-port* tls-context)))
          (sb-thread:make-thread (lambda () (hclo:run server)) :name "hclo-evloop-tls-http2")

          (let ((response (uiop:run-program
                            (list "curl" "-sk" "--http2" "-i" "-w" "|||HTTPVER:%{http_version}|||"
                                  (format nil "https://127.0.0.1:~d/" *tls-listener-http2-port*))
                            :output :string)))
            (is (search "|||HTTPVER:2|||" response))
            (is (search "id=99" response))
            (is (search "x-custom-foo: bar" (string-downcase response)))))
      (ignore-errors (delete-file cert))
      (ignore-errors (delete-file key)))))
