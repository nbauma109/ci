# Only actual review output from the known GitHub apps; not arbitrary chat or PR descriptions.
def qodo: . == "qodo-code-review[bot]" or . == "qodo-free-for-open-source-projects[bot]" or . == "qodo-merge-pro[bot]";
def greptile: . == "greptile-apps[bot]";
def kai: . == "kaicontext[bot]";
def new_comment_review($login):
    if ($login | qodo) then test("(?m)^(<h3>Code Review by Qodo</h3>|### Code Review by Qodo)[[:space:]]*$")
    elif ($login | greptile) then contains("<!-- greptile_summary -->")
    else false end;
def new_comment_head($login; $repo; $sha):
    if ($login | qodo) then contains("<!-- https://github.com/" + $repo + "/commit/" + $sha + " -->")
    elif ($login | greptile) then
        # The footer links the exact last reviewed commit. Never infer it from the PR head or time.
        (split("\n") | any(.[]; contains("Last reviewed commit:") and
            contains("](https://github.com/" + $repo + "/commit/" + $sha + ")")))
    else false end;
def new_comment_clean($login):
    if ($login | qodo) then
        test("(?m)^(<h3>Great, no issues found!</h3>|### Great, no issues found!)[[:space:]]*$")
        and contains("Qodo reviewed your code and found no material issues that require review")
    elif ($login | greptile) then
        contains("<!-- greptile_confidence_score:5 -->")
        and test("(?m)^(<h2>Confidence Score: 5/5([<]|$)|## Confidence Score: 5/5[[:space:]]*$|### Confidence Score: 5/5[[:space:]]*$)")
    else false end;
def kai_clean:
    # Kai posts a marked native review with HTML badge links in the first heading.
    # Inspect only that heading; later prose or quoted verdicts cannot approve.
    startswith("<!-- kai-review -->\n") and
        (split("\n") | .[1] // "" | gsub("<[^>]*>"; "") |
            test("^#{1,6} Kai review ·[[:space:]]+Ready to merge \\(10/10\\)[[:space:]]*$"));
