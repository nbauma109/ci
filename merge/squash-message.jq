# The body of the squash commit of a contributor's pull request, from its commits: what GitHub writes
# from the messages of the commits, and the credit of the author.  A body given to a merge replaces
# the one of GitHub, so it has to be written in full.
#
# The input is the array of the commits; $name, $login and $id are those of the author.
def trailer: test("^\\s*co-authored-by:"; "i");
def trim: sub("^\\s+"; "") | sub("\\s+$"; "");

($name | gsub("[\r\n<>]"; " ") | trim | if . == "" then $login else . end) as $author
| [.[] | select((.parents | length) < 2) | .commit.message | gsub("\r"; "") | split("\n")] as $messages
| ($messages | map({
    subject: .[0],
    body: (.[1:] | map(select(trailer | not)) | join("\n") | trim)
  })) as $commits
| (if ($commits | length) == 1 then $commits[0].body
   else $commits | map("* \(.subject)" + (if .body == "" then "" else "\n\n\(.body)" end)) | join("\n\n")
   end) as $body
# The author first, then whoever the commits name, each once.
| (reduce (["Co-authored-by: \($author) <\($id)+\($login)@users.noreply.github.com>"]
      + ($messages | add // [] | map(select(trailer) | trim)))[] as $line
    ([]; if any(.[]; ascii_downcase == ($line | ascii_downcase)) then . else . + [$line] end)) as $trailers
| [$body, "Contributed by \($author) (\($login)).", "---------", ($trailers | join("\n"))]
| map(select(. != "")) | join("\n\n")
