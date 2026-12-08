. "$PSScriptRoot/../Private/Dns.private.ps1"

function Get-DnsTtl {
  <#
    .SYNOPSIS
      Shows the records and TTLs a domain's own authoritative nameservers publish for one or more names.
    .DESCRIPTION
      Finds each name's zone nameservers, then asks every one directly, so the TTL is the configured value
      (not a resolver's countdown) and a server that hasn't picked up a change stands out.
      - Alias (CNAME): shows the CNAME only; its addresses live in the target's zone.
      - Otherwise: shows A and AAAA. A leftover AAAA sends IPv6 visitors to the old host.
      - Rows sort by name (in the order passed), type, then server.
    .EXAMPLE
      PS C:\> Get-DnsTtl www.example.com
      Shows the CNAME, or the A and AAAA records, from each nameserver.
    .EXAMPLE
      PS C:\> Get-DnsTtl example.com -Type AAAA
      Shows only the IPv6 records.
    .EXAMPLE
      PS C:\> Get-DnsTtl example.com, www.example.com -RepeatSeconds 30
      PS C:\> ipconfig /flushdns
      Watches a go-live, redrawing every 30 seconds until Ctrl+C, then clears this machine's DNS cache.
  #>
  [CmdletBinding()]
  param (
    # Names to check, such as the apex and www
    [Parameter(Mandatory = $true, Position = 0, ValueFromPipeline = $true)]
    [string[]]$Name,
    # Address types to show; a CNAME always shows
    [ValidateSet('A', 'AAAA')]
    [string[]]$Type = @('A', 'AAAA'),
    # Redraws on this interval until Ctrl+C; omit to run once
    [ValidateRange(1, 86400)]
    [int]$RepeatSeconds
  )

  begin {
    $names = [System.Collections.Generic.List[string]]::new()
  }

  process {
    $names.AddRange($Name)
  }

  end {
    if (-not $RepeatSeconds) {
      GetDnsTtlTable $names.ToArray() $Type
      return
    }

    while ($true) {
      $rows = GetDnsTtlTable $names.ToArray() $Type   # query before clearing, so the last table stays up meanwhile
      Clear-Host
      Write-Host "Checked $(Get-Date -Format 'HH:mm:ss'); next in $($RepeatSeconds)s (Ctrl+C to stop)" -ForegroundColor Cyan
      $rows | Format-Table -AutoSize | Out-Host
      Start-Sleep -Seconds $RepeatSeconds
    }
  }
}
