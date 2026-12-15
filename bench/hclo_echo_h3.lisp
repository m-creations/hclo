;;; SPDX-FileCopyrightText: © 2023 m-creations GmbH
;;; SPDX-License-Identifier: AGPL-3.0-or-later

(load "~/quicklisp/setup.lisp")
(push (uiop:pathname-parent-directory-pathname
       (uiop:pathname-directory-pathname *load-truename*))
      asdf:*central-registry*)
(ql:quickload :hclo)
(in-package :hclo)

;;; hclo_echo.lisp over QUIC and HTTP/3; needs bench_cert.pem and bench_key.pem in the cwd.

(let* ((server (make-server))
       (host (add-host server "default" 65535))
       (tls-context (make-tls-context "bench_cert.pem" "bench_key.pem")))
  (assert tls-context)
  (register-handler host "/"
                     (lambda (req)
                       (respond req 200 "OK"
                                :headers '(("Content-Type" . "text/plain"))
                                :body (format nil "Hello, World!~%"))))
  (assert (zerop (listen-on-quic server "127.0.0.1" 8445 tls-context)))
  (run server))
