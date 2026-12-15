;;; SPDX-FileCopyrightText: © 2023 m-creations GmbH
;;; SPDX-License-Identifier: AGPL-3.0-or-later

(load "~/quicklisp/setup.lisp")
(ql:quickload :hunchentoot)
(in-package :hunchentoot)

(define-easy-handler (echo :uri "/") ()
  (setf (content-type*) "text/plain")
  (format nil "Hello, World!~%"))

(start (make-instance 'easy-acceptor :port 8082 :address "127.0.0.1"))
(loop (sleep 3600))
