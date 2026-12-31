# The issues a pull request says it closes. GitHub fills closingIssuesReferences only for pull requests
# to the default branch, so the description is read as well. An issue of another repository is left out: its number means another
# issue here. For that, the caller asks for url too. Used by run_orchestrator.sh and holdout.sh.
((.url // "" | ascii_downcase) as $url
 | [.closingIssuesReferences[]? | ("/\(.repository.owner.login)/\(.repository.name)/pull/" | ascii_downcase) as $here
     | select(.repository == null or $url == "" or ($url | contains($here))) | .number]
 + [(.body // "") | scan("(?i)\\b(?:close[sd]?|fix(?:e[sd])?|resolve[sd]?):?\\s+#([0-9]+)") | .[0] | tonumber]
 | unique)
