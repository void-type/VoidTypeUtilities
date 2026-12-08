# Asks one server for one type. A server without the record still replies (SOA in Authority),
# so only an empty result is a dropped query, retried once.
function GetDnsAnswer {
  param(
    [string]$Name,
    [string]$Server,
    [string]$Type
  )

  $err = $null
  foreach ($try in 1..2) {
    $reply = Resolve-DnsName $Name -Type $Type -Server $Server -DnsOnly -QuickTimeout -ErrorAction SilentlyContinue -ErrorVariable err
    if ($reply) {
      return [pscustomobject]@{
        Replied = $true
        Answers = @($reply | Where-Object { $_.Section -eq 'Answer' -and $_.Name -eq $Name -and $_.Type -eq $Type })
      }
    }
  }

  return [pscustomobject]@{ Replied = $false; Error = if ($err) { $err[0].Exception.Message } else { '' } }
}

function NewDnsTtlRow {
  param($Name, $Server, $Type, $TTL, $Value)

  return [pscustomobject]@{ Server = $Server; Name = $Name; Type = $Type; TTL = $TTL; Value = $Value }
}

# The zone's nameservers: from the closest parent (or the name itself) that has NS records.
function GetDnsZoneServers {
  param(
    [string]$Name
  )

  $labels = $Name.TrimEnd('.').Split('.')
  for ($i = 0; $i -lt $labels.Count - 1; $i++) {
    $candidate = $labels[$i..($labels.Count - 1)] -join '.'
    $ns = Resolve-DnsName $candidate -Type NS -DnsOnly -ErrorAction SilentlyContinue | Where-Object { $_.Type -eq 'NS' -and $_.Name -eq $candidate }
    if ($ns) {
      return $ns.NameHost | Sort-Object -Unique
    }
  }
}

function GetDnsTtlRows {
  param(
    [string]$Name,
    [string[]]$Type
  )

  $servers = GetDnsZoneServers $Name
  if (-not $servers) {
    NewDnsTtlRow $Name '' '(no zone)' $null 'No NS records for this name or its parents'
    return
  }

  foreach ($s in $servers) {
    $cname = GetDnsAnswer $Name $s 'CNAME'
    if (-not $cname.Replied) {
      NewDnsTtlRow $Name $s '(no answer)' $null $cname.Error
      continue
    }
    if ($cname.Answers) {
      foreach ($a in $cname.Answers) { NewDnsTtlRow $Name $s 'CNAME' $a.TTL $a.NameHost }
      continue
    }

    $shown = $false
    foreach ($t in $Type) {
      $result = GetDnsAnswer $Name $s $t
      if (-not $result.Replied) {
        NewDnsTtlRow $Name $s "(no $t answer)" $null $result.Error
        $shown = $true
        continue
      }
      foreach ($a in $result.Answers) {
        NewDnsTtlRow $Name $s $t $a.TTL $a.IPAddress
        $shown = $true
      }
    }
    if (-not $shown) {
      NewDnsTtlRow $Name $s '(no record)' $null ''
    }
  }
}

# Rows for every name, sorted by name (in the order passed), type, then server.
function GetDnsTtlTable {
  param(
    [string[]]$Name,
    [string[]]$Type
  )

  $typeRank = @{ CNAME = 0; A = 1; AAAA = 2 }
  $Name | ForEach-Object { GetDnsTtlRows $_ $Type } | Sort-Object `
    @{ Expression = { [array]::IndexOf($Name, $_.Name) } },
    @{ Expression = { if ($typeRank.ContainsKey($_.Type)) { $typeRank[$_.Type] } else { 3 } } },
    Server, Value
}
