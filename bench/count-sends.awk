# Independent endpoint pair is derived from the listening port and connected client, not from trace content.
$1 == "B50918_CASE" {
  k = $2 ":" $3; name = $4
  if (name !~ /^\/(sync\/large|deferred\/(large|small))$/ || k in names || name in found) bad=1
  names[k]=name; found[name]=1; next
}
$1 == "B50918_SEND" {
  k=$2 ":" $3
  if (k in names) {
    if ($5 !~ /^[0-9]+$/ || $5 < 1) bad=1
    bytes[k]+=$5; sends[names[k]]++
  }
  next
}
$1 == "B50918_WIRE" {
  k=$2 ":" $3
  if (!(k in names) || k in wire || $4 !~ /^[0-9]+$/ || $4 < 1) bad=1
  wire[k]=$4; next
}
END {
  for (k in names) if (!(k in wire) || wire[k] != bytes[k]) bad=1
  if (!found["/sync/large"] || !found["/deferred/large"] || !found["/deferred/small"] || bad) {
    print "Incomplete or ambiguous server-side observations; no comparison." > "/dev/stderr"; exit 2
  }
  printf "%d %d %d\n", sends["/sync/large"], sends["/deferred/large"], sends["/deferred/small"]
}
