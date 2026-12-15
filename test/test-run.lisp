;;; SPDX-FileCopyrightText: © 2023 m-creations GmbH
;;; SPDX-License-Identifier: AGPL-3.0-or-later

(cl:in-package :cl-user)

(in-package #:hclo-test)

(let ((context (hu.dwim.stefil:without-debugging (test-hclo))))
  (destructuring-bind (&key number-of-tests-run number-of-assertions number-of-failures
                       &allow-other-keys)
      (hu.dwim.stefil:extract-test-run-statistics context)
    (format t "~&~%~d test~:p run, ~d assertion~:p, ~d failure~:p~%"
            number-of-tests-run number-of-assertions number-of-failures)
    (finish-output)
    (unless (zerop number-of-failures)
      ;; name the failed tests
      (loop for d across (hu.dwim.stefil::failure-descriptions-of context)
            do (format t "~&FAILED: ~a~%" d))
      (finish-output)
      (sb-ext:exit :code 1))))
