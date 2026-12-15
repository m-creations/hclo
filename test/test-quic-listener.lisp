;;; SPDX-FileCopyrightText: © 2023 m-creations GmbH
;;; SPDX-License-Identifier: AGPL-3.0-or-later

(cl:in-package :cl-user)

(in-package #:hclo-test)

(defparameter *h3-client* "h2o-httpclient") ; from the h2o package, on PATH

(deftest quic-listener-serves-http3 ()
  (let* ((server (hclo:make-server))
         (host (hclo:add-host server "default" 65535))
         (cert (format nil "/tmp/hclo-test-quic-cert-~d.pem" (sb-unix:unix-getpid)))
         (key (format nil "/tmp/hclo-test-quic-key-~d.pem" (sb-unix:unix-getpid))))
    (is (zerop (nth-value 2 (uiop:run-program
                             (list "sh" "-c" (format nil "command -v ~a" *h3-client*))
                             :ignore-error-status t))))
    (hclo:register-handler
     host "/"
     (lambda (req)
       (hclo:respond req 200 "OK"
                     :headers '(("Content-Type" . "text/plain")
                                ("X-Custom-Foo" . "bar"))
                     :body (format nil "id=7~%"))))
    (is (zerop (hclo:listen-on server "127.0.0.1" *quic-listener-plain-port*)))

    (uiop:run-program (list "openssl" "req" "-x509" "-newkey" "rsa:2048" "-nodes"
                             "-keyout" key "-out" cert "-days" "1" "-subj" "/CN=localhost")
                       :error-output nil)
    (unwind-protect
        (let ((tls-context (hclo:make-tls-context cert key)))
          (is tls-context)
          (is (zerop (hclo:listen-on-quic server "127.0.0.1" *quic-listener-quic-port* tls-context)))
          (sb-thread:make-thread (lambda () (hclo:run server)) :name "hclo-evloop-quic-listener")

          ;; headers go to stderr, the body to stdout: capture both
          (let ((response (uiop:run-program
                            (list *h3-client* "-3" "100" "-k"
                                  (format nil "https://127.0.0.1:~d/" *quic-listener-quic-port*))
                            :output :string :error-output :output)))
            (is (search "HTTP/3 200" response))
            (is (search "id=7" response))
            ;; raw search: the header name must arrive lowercased
            (is (search "x-custom-foo: bar" response)))

          (let ((response (http-get *quic-listener-plain-port* "/")))
            (is (search "200" response))
            (is (search "id=7" response))))
      (ignore-errors (delete-file cert))
      (ignore-errors (delete-file key)))))
