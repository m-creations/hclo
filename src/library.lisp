;;; SPDX-FileCopyrightText: © 2023 m-creations GmbH
;;; SPDX-License-Identifier: AGPL-3.0-or-later

(cl:in-package :hclo)

(pushnew (asdf:system-relative-pathname :hclo "libhclo/build/") cffi:*foreign-library-directories* :test #'equal)

(cffi:define-foreign-library libhclo
  (:unix (:or #.(namestring (asdf:system-relative-pathname :hclo "libhclo/build/libhclo.so"))
              (:default "libhclo")))
  (t (:default "libhclo")))

(cffi:use-foreign-library libhclo)
