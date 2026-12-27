; Fed to clipscli on stdin. Deliberately exercises more than arithmetic: a
; deftemplate, a rule, assert + run, and printout -- i.e. the parser, the rule
; engine and the router, which is most of what a CLIPS interpreter is for.
(deftemplate item (slot n))
(defrule cube-it
   (item (n ?n))
   =>
   (printout t "CUBE " (* ?n ?n ?n) crlf))
(assert (item (n 3)))
(run)
(printout t "SMOKE-OK" crlf)
(exit)
