# The issues a pull request says it closes. GitHub fills closingIssuesReferences only for pull requests
# to the default branch, so the description is read as well. Used by run_orchestrator.sh and holdout.sh.
([.closingIssuesReferences[]?.number]
 + [(.body // "") | scan("(?i)\\b(?:close[sd]?|fix(?:e[sd])?|resolve[sd]?):?\\s+#([0-9]+)") | .[0] | tonumber]
 | unique)
