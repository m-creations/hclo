;;; SPDX-FileCopyrightText: © 2023 m-creations GmbH
;;; SPDX-License-Identifier: AGPL-3.0-or-later

(load "~/quicklisp/setup.lisp")
(push (uiop:pathname-parent-directory-pathname
       (uiop:pathname-directory-pathname *load-truename*))
      asdf:*central-registry*)
(ql:quickload :hclo)
(in-package :hclo)

(let* ((server (make-server))
       (host (add-host server "default" 65535)))
  (register-handler host "/"
                     (lambda (req)
                       (respond req 200 "OK"
                                :headers '(("Content-Type" . "text/plain"))
                                :body (format nil "Hello, World!~%"))))
  (assert (zerop (listen-on server "127.0.0.1" 8081)))
  (run server))
