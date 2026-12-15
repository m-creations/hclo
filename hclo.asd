;;; SPDX-FileCopyrightText: © 2023 m-creations GmbH
;;; SPDX-License-Identifier: AGPL-3.0-or-later

(asdf:defsystem #:hclo
  :description "Common Lisp handlers for the h2o HTTP server, via the libhclo C shim"
  :license "AGPL-3.0-or-later"
  :depends-on (:cl-autowrap)
  :pathname "src"
  :serial t
  :components
  ((:file "package")
   (:file "library")
   (:file "autowrap")
   (:file "hclo")))

(asdf:defsystem #:hclo/test
  :depends-on (:hclo :hu.dwim.stefil)
  :pathname "test"
  :serial t
  :components
  ((:file "test-common")
   (:file "test-dispatch")
   (:file "test-deferred-responses")
   (:file "test-streaming-responses")
   (:file "test-async-worker-pool")
   (:file "test-tls-listener")
   (:file "test-tls-configuration")
   (:file "test-quic-listener")
   (:file "test-http-client")
   (:file "test-run")))
