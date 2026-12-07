;;; org-review-tests.el --- Tests for the org-review fork  -*- lexical-binding: t; -*-

;; Run: emacs --batch -Q -L . -l tests/org-review-tests.el -f ert-run-tests-batch-and-exit

(require 'ert)
(require 'cl-lib)
(require 'org-review)

(defun org-review-test--today (&optional days)
  "Naked date string for today plus DAYS."
  (format-time-string "%Y-%m-%d %a" (time-add (current-time) (days-to-time (or days 0)))))

(defmacro org-review-test--with-org (content &rest body)
  "Run BODY in an Org buffer holding CONTENT, point on the first heading."
  (declare (indent 1))
  `(with-temp-buffer
     (let ((org-todo-keywords '((sequence "TODO(t)" "WAITING(w@/!)" "|" "DONE(d)" "CANCELLED(c@)")))
           (org-log-into-drawer t)
           (org-review-last-timestamp-format 'inactive)
           (org-review-next-timestamp-format 'inactive)
           (org-review-state-delays '(("WAITING" . "+14d")))
           (org-review-log-into-drawer t)
           (org-review-prompt-next-date nil)
           (org-review-sets-next-date t))
       (insert ,content)
       (org-mode)
       (goto-char (point-min))
       ,@body)))

(defun org-review-test--goto (heading)
  (goto-char (point-min))
  (re-search-forward (concat "^\\*+ .*" (regexp-quote heading)))
  (org-back-to-heading t))

;;; Formats

(ert-deftest org-review-format-date-ignores-brackets-in-formats ()
  (let ((org-time-stamp-formats '("<%Y-%m-%d %a>" . "<%Y-%m-%d %a %H:%M>")))
    (should (equal (org-review--format-date) (org-review-test--today))))
  (let ((org-time-stamp-formats '("%Y-%m-%d %a" . "%Y-%m-%d %a %H:%M")))
    (should (equal (org-review--format-date) (org-review-test--today)))))

(ert-deftest org-review-parse-date-accepts-all-three-formats ()
  (dolist (s '("2026-12-07 Mon" "[2026-12-07 Mon]" "<2026-12-07 Mon>"))
    (should (equal (format-time-string "%F" (org-review--parse-date s)) "2026-12-07"))))

(ert-deftest org-review-insert-last-review-writes-inactive ()
  (org-review-test--with-org "* TODO a\n"
    (let ((org-review-state-delays nil) (org-review-delay "+1m"))
      (org-review-insert-last-review)
      (should (equal (org-entry-get nil "LAST_REVIEW")
                     (concat "[" (org-review-test--today) "]")))
      (should (string-match-p "\\`\\[[0-9-]+ [A-Za-z]+\\]\\'"
                              (org-entry-get nil "NEXT_REVIEW"))))))

;;; Delays

(ert-deftest org-review-entry-delay-order ()
  (org-review-test--with-org
      (concat "* Parent\n:PROPERTIES:\n:REVIEW_DELAY: +3m\n:END:\n"
              "** TODO plain\n"
              "** WAITING waiting\n"
              "** WAITING own\n:PROPERTIES:\n:REVIEW_DELAY: +1w\n:END:\n"
              "* TODO orphan\n")
    (org-review-test--goto "plain")   (should (equal (org-review-entry-delay) "+3m"))
    (org-review-test--goto "waiting") (should (equal (org-review-entry-delay) "+14d"))
    (org-review-test--goto "own")     (should (equal (org-review-entry-delay) "+1w"))
    (let ((org-review-delay "+1m"))
      (org-review-test--goto "orphan") (should (equal (org-review-entry-delay) "+1m")))))

;;; Due

(ert-deftest org-review-toreview-reads-inactive-next ()
  (org-review-test--with-org
      (format "* TODO past\n:PROPERTIES:\n:NEXT_REVIEW: [%s]\n:END:\n* TODO future\n:PROPERTIES:\n:NEXT_REVIEW: [%s]\n:END:\n* TODO never\n"
              (org-review-test--today -1) (org-review-test--today 5))
    (org-review-test--goto "past")   (should (org-review-toreview-p))
    (org-review-test--goto "future") (should-not (org-review-toreview-p))
    (org-review-test--goto "never")
    (should-not (org-review-toreview-p))
    (let ((org-review-unreviewed t)) (should (org-review-toreview-p)))))

(ert-deftest org-review-last-review-plus-state-delay ()
  (org-review-test--with-org
      (format "* WAITING w\n:PROPERTIES:\n:LAST_REVIEW: [%s]\n:END:\n* WAITING x\n:PROPERTIES:\n:LAST_REVIEW: [%s]\n:END:\n"
              (org-review-test--today -15) (org-review-test--today -10))
    (org-review-test--goto "w") (should (org-review-toreview-p))
    (org-review-test--goto "x") (should-not (org-review-toreview-p))))

(ert-deftest org-review-last-planned-counts-whole-days ()
  ;; Reviewed 13 days ago with a 14-day delay: due tomorrow, not today;
  ;; reviewed 14 days ago: due today.
  (org-review-test--with-org
      (format "* WAITING edge\n:PROPERTIES:\n:LAST_REVIEW: [%s]\n:END:\n* WAITING on\n:PROPERTIES:\n:LAST_REVIEW: [%s]\n:END:\n"
              (org-review-test--today -13) (org-review-test--today -14))
    (org-review-test--goto "edge") (should-not (org-review-toreview-p))
    (org-review-test--goto "on")   (should (org-review-toreview-p))))

;;; Marking reviewed

(ert-deftest org-review-mark-reviewed-in-org-buffer ()
  (org-review-test--with-org "* WAITING w\n"
    (org-review-mark-reviewed)
    (should (equal (org-entry-get nil "LAST_REVIEW") (concat "[" (org-review-test--today) "]")))
    (should (equal (org-entry-get nil "NEXT_REVIEW") (concat "[" (org-review-test--today 14) "]")))
    (should (string-match-p (concat "^- Reviewed, next review " (regexp-quote (org-review-test--today 14))
                                    " \\[[0-9-]+ [A-Za-z]+ [0-9:]+\\]$")
                            (buffer-string)))
    (should (string-match-p ":LOGBOOK:" (buffer-string)))))

(ert-deftest org-review-mark-reviewed-with-note ()
  (org-review-test--with-org "* WAITING w\n"
    (cl-letf (((symbol-function 'read-string) (lambda (&rest _) "nudged Emily")))
      (org-review-mark-reviewed '(4)))
    (should (string-match-p "\\] \\\\\\\\\n  nudged Emily\n" (buffer-string)))))

(ert-deftest org-review-mark-reviewed-prompts-with-default ()
  (org-review-test--with-org "* TODO t\n:PROPERTIES:\n:REVIEW_DELAY: +1w\n:END:\n"
    (let ((org-review-prompt-next-date t) seen)
      (cl-letf (((symbol-function 'org-read-date)
                 (let ((orig (symbol-function 'org-read-date)))
                   (lambda (&optional with-time to-time from-string prompt default-time &rest rest)
                     (if from-string
                         (apply orig with-time to-time from-string prompt default-time rest)
                       (setq seen default-time)
                       (time-add (current-time) (days-to-time 3)))))))
        (org-review-mark-reviewed))
      (should (equal (format-time-string "%Y-%m-%d %a" seen) (org-review-test--today 7)))
      (should (equal (org-entry-get nil "NEXT_REVIEW") (concat "[" (org-review-test--today 3) "]"))))))

(ert-deftest org-review-mark-reviewed-from-agenda-marker ()
  (org-review-test--with-org "* TODO a\n* TODO b\n"
    (org-review-test--goto "b")
    (let ((m (point-marker))
          (org-buf (current-buffer)))
      (with-temp-buffer
        (org-agenda-mode)
        (let ((inhibit-read-only t))
          (insert (propertize "  b\n" 'org-hd-marker m 'org-marker m)))
        (goto-char (point-min))
        (org-review-bulk-mark-reviewed))
      (with-current-buffer org-buf
        (org-review-test--goto "b")
        (should (org-entry-get nil "LAST_REVIEW"))
        (org-review-test--goto "a")
        (should-not (org-entry-get nil "LAST_REVIEW"))))))

(ert-deftest org-review-after-review-hook-runs ()
  (org-review-test--with-org "* TODO a\n"
    (let* ((ran nil)
           (org-review-after-review-hook (list (lambda () (setq ran (org-get-heading t t t t))))))
      (org-review-mark-reviewed)
      (should (equal ran "a")))))

;;; State mode

(defmacro org-review-test--with-state-mode (&rest body)
  (declare (indent 0))
  `(unwind-protect
       (progn (org-review-state-mode 1) ,@body)
     (org-review-state-mode -1)))

(ert-deftest org-review-state-enter-and-leave-noninteractive ()
  (org-review-test--with-org "* TODO a\n"
    (org-review-test--with-state-mode
      (let ((org-todo-log-states nil))
        (org-todo "WAITING")
        (should (equal (org-entry-get nil "NEXT_REVIEW") (concat "[" (org-review-test--today 14) "]")))
        (org-todo "TODO")
        (should-not (org-entry-get nil "NEXT_REVIEW"))))))

(ert-deftest org-review-state-interactive-without-note-prompts ()
  (org-review-test--with-org "* TODO a\n"
    (org-review-test--with-state-mode
      (let ((noninteractive nil) (this-command 'org-todo) (org-todo-log-states nil) asked)
        (cl-letf (((symbol-function 'org-review--read-next)
                   (lambda (default) (setq asked default) (time-add (current-time) (days-to-time 2)))))
          (org-todo "WAITING"))
        (should (equal (format-time-string "%Y-%m-%d %a" asked) (org-review-test--today 14)))
        (should (equal (org-entry-get nil "NEXT_REVIEW") (concat "[" (org-review-test--today 2) "]")))))))

(ert-deftest org-review-state-interactive-with-note-defers-prompt ()
  (org-review-test--with-org "* TODO a\n"
    (org-review-test--with-state-mode
      (let ((noninteractive nil) (this-command 'org-todo) asked)
        (cl-letf (((symbol-function 'org-review--read-next)
                   (lambda (default) (setq asked default) (time-add (current-time) (days-to-time 5))))
                  ((symbol-function 'run-at-time)
                   (lambda (_time _repeat fn &rest args) (apply fn args))))
          ;; WAITING(w@/!) sets up a note; the prompt must wait for it.
          (org-todo "WAITING")
          (should-not asked)
          (should org-review--pending)
          (should (equal (org-entry-get nil "NEXT_REVIEW") (concat "[" (org-review-test--today 14) "]")))
          ;; Take the note the way the post-command hook would.
          (org-add-log-note)
          (insert "Waiting on Jeff")
          (org-store-log-note))
        (should asked)
        (should-not org-review--pending)
        (goto-char (point-min))
        (should (equal (org-entry-get nil "NEXT_REVIEW") (concat "[" (org-review-test--today 5) "]")))
        (should (string-match-p "Waiting on Jeff" (buffer-string)))))))

(ert-deftest org-review-state-bulk-change-sets-default-silently ()
  (org-review-test--with-org "* TODO a\n"
    (org-review-test--with-state-mode
      (let ((noninteractive nil) (this-command 'org-agenda-bulk-action) (org-todo-log-states nil))
        (cl-letf (((symbol-function 'org-review--read-next)
                   (lambda (_) (error "Should not prompt"))))
          (org-todo "WAITING"))
        (should (equal (org-entry-get nil "NEXT_REVIEW") (concat "[" (org-review-test--today 14) "]")))))))

;;; org-review-tests.el ends here
