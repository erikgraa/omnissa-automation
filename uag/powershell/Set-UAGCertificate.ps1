  <#
    .DESCRIPTION
    Sets Horizon Connection Server URL and thumbprint for the Horizon edge service on an UAG.

    .PARAMETER Server
    Specifies the UAG server.

    .PARAMETER Port
    Specifies the UAG port.

    .PARAMETER Credential
    Specifies the credential with which to log onto the UAG.

    .PARAMETER CertificateType
    The certificate type that is to be changed. Valid values are Admin or Internet.

    .PARAMETER CertificateChainFilePath
    The file path to the certificate chain in PEM format.

    .PARAMETER PrivateKeyFilePath    
    The file path to the certificate's unencrypted RSA key.

    .PARAMETER PfxFilePath
    The file path to the PFX certificate bundle.

    .PARAMETER PfxPassword
    The password of the PFX bundle.

    .PARAMETER PfxAlias   
    The alias to be used for the certificate held in the PFX file.                 

    .PARAMETER SkipCertificateCheck
    Skips validation of the UAG's certificate.
  
    .EXAMPLE
    $credential = Get-Credential
    $pfxPassword = Read-Host -AsSecureString
    Set-UAGCertificate -Server 'uag.fqdn' -Credential $credential -CertificateType Internet -PfxFilePath 'C:\Temp\internet-certificate.pfx' -PfxPassword $pfxPassword

    .EXAMPLE
    $credential = Get-Credential
    $pfxPassword = Read-Host -AsSecureString
    Set-UAGCertificate -Server 'uag.fqdn' -Credential $credential -CertificateType Admin -CertificateChainFilePath 'C:\Temp\internet-certificate.crt' -PrivateKeyFilePath 'C:\Temp\internet-certificate.key'

    .OUTPUTS
    Void.
    PSCustomObject.

    .LINK
    https://uag.fqdn:9443/swagger-ui/index.html
#>

function Set-UAGCertificate {
  [CmdletBinding(SupportsShouldProcess=$true, ConfirmImpact = 'Medium')]
  [OutputType([Void], [PSCustomObject])]
  param(
    [Parameter(Mandatory = $true)]
    [ValidateNotNullOrEmpty()]
    [String]$Server,

    [Parameter(Mandatory = $false)]
    [ValidateNotNullOrEmpty()]
    [UInt16]$Port = 9443,

    [Parameter(Mandatory = $true)]
    [ValidateNotNullOrEmpty()]
    [System.Management.Automation.PSCredential]
    [System.Management.Automation.Credential()]$Credential,

    [Parameter(Mandatory = $true)]
    [ValidateSet('Admin', 'Internet')]
    [String]$CertificateType,

    [Parameter(Mandatory = $true, ParameterSetName = 'Pem')]
    [ValidateNotNullOrEmpty()]
    [String]$PrivateKeyFilePath,

    [Parameter(Mandatory = $true, ParameterSetName = 'Pem')]
    [ValidateNotNullOrEmpty()]
    [String]$CertificateChainFilePath,

    [Parameter(Mandatory = $true, ParameterSetName = 'Pfx')]
    [ValidateNotNullOrEmpty()]
    [String]$PfxFilePath,

    [Parameter(Mandatory = $true, ParameterSetName = 'Pfx')]
    [ValidateNotNullOrEmpty()]
    [System.Security.SecureString]$PfxPassword,    

    [Parameter(Mandatory = $false, ParameterSetName = 'Pfx')]
    [ValidateNotNullOrEmpty()]
    [String]$PfxAlias,

    [Parameter(Mandatory=$false)]
    [Switch]$SkipCertificateCheck,

    [Parameter(Mandatory=$false)]
    [Switch]$PassThru
  )

  begin {
$code= @"
        using System.Net;
        using System.Security.Cryptography.X509Certificates;
        public class TrustAllCertsPolicy : ICertificatePolicy {
            public bool CheckValidationResult(ServicePoint srvPoint, X509Certificate certificate, WebRequest request, int certificateProblem) {
                return true;
            }
        }
"@    

    if (-not($Server -match 'https://')) {
      $serverUri = ('https://{0}' -f $Server)
    }

    $baseUri = ('{0}:{1}' -f $serverUri, $Port)

    $base64 = [System.Convert]::ToBase64String([System.Text.Encoding]::ASCII.GetBytes(('{0}:{1}' -f $credential.GetNetworkCredential().UserName, $credential.GetNetworkCredential().Password)))

    $headers = @{
      'Content-Type' = 'application/json;charset=UTF-8'
      'Authorization' = ('Basic {0}' -f $base64)
    }

    $splat = @{}

    $body = [Ordered]@{}

    $certificateTypeHash = @{
      'Admin' = @{
        'identifier' = 'admin-certificate'
        'entity' = 'ADMIN'
      }
      'Internet' = @{
        'identifier' = 'internet-certificate'
        'entity' = 'END_USER'
      }
    }    

    $body.Add('identifier',$certificateTypeHash.Get_Item($CertificateType).identifier)

    if ($CertificateType -eq 'Admin') {
      $body.Add('defaultSSL', $false)
    }
    elseif ($CertificateType -eq 'Internet') {
      $body.Add('defaultSSL', $true)
    }

    $restUri = ('{0}/{1}/{2}' -f $baseUri, 'rest/v1/config/multicerts/ssl', $certificateTypeHash.Get_Item($CertificateType).entity)    

    $body.Add('entity',$certificateTypeHash.Get_Item($CertificateType).entity)        

    if ($PSBoundParameters.ContainsKey('SkipCertificateCheck')) {
      if ((Get-Command -Name Invoke-RestMethod).Parameters.ContainsKey('SkipCertificateCheck')) {
        $splat.Add('SkipCertificateCheck', $true)
      }
      else {
        Add-Type -TypeDefinition $code -Language CSharp
        [System.Net.ServicePointManager]::CertificatePolicy = New-Object TrustAllCertsPolicy
      }
    }

    $splat.Add('Headers', $headers)    

    if ($PSCmdlet.ParameterSetName -eq 'Pfx') {
      try {
        $pfxCertificateFilePath = Get-Item -LiteralPath $PfxFilePath -ErrorAction Stop
        $pfxSplat = @{}

        if ($PSBoundParameters.ContainsKey('PfxPassword')) {
          $pfxSplat.Add('Password', $PfxPassword)
        }

        $null = Get-PfxData -FilePath $pfxCertificateFilePath.FullName -ErrorAction Stop @pfxSplat

        $pfxKeystore = [Convert]::ToBase64String([System.IO.File]::ReadAllBytes($pfxCertificateFilePath.FullName))        
      }
      catch {
        $record = $_
        $record.ErrorDetails = [System.Management.Automation.ErrorDetails]::new(("Could not open PFX file '{0}'. No certificate was uploaded: {1}" -f $pfxCertificateFilePath.FullName, $record.Exception.Message))
        $PSCmdlet.ThrowTerminatingError($record)
      }

      $body.Add('pfxKeystore', $pfxKeystore)
      
      $pfxPasswordPlainText = [System.Net.NetworkCredential]::new("", $PfxPassword).Password
      $body.Add('password', $pfxPasswordPlainText)

      $body.Add('pfxAlias', $pfxAlias)
    }
    elseif ($PSCmdlet.ParameterSetName -eq 'Pem') {
      $pemPrivateKeyFilePath = Get-Item -LiteralPath $PrivateKeyFilePath -ErrorAction Stop
      $pemPrivateKey = Get-Content -Path $pemPrivateKeyFilePath.FullName -Raw -ErrorAction Stop
      $pattern = '\A\s*-----BEGIN RSA PRIVATE KEY-----\r?\n[A-Za-z0-9+/=\s]+\r?\n-----END RSA PRIVATE KEY-----\s*\z'

      if ($pemPrivateKey -cnotmatch $pattern) {
        throw ("Expected one unencrypted PKCS#1 RSA private key in '{0}'." -f $pemPrivateKeyFilePath.FullName)
      }

      $pemCertificateChainFilePath = Get-Item -LiteralPath $CertificateChainFilePath -ErrorAction Stop
      $pemCertificateChain = Get-Content -Path $pemCertificateChainFilePath.FullName -Raw -ErrorAction Stop
      $pattern = [regex]'-----BEGIN CERTIFICATE-----\r?\n[A-Za-z0-9+/=\s]+?\r?\n-----END CERTIFICATE-----'
      $blocks = $pattern.Matches([string]$pemCertificateChain)

      if ($blocks.Count -eq 0 -or -not [string]::IsNullOrWhiteSpace($pattern.Replace([string]$pemCertificateChain, ''))) {
        throw("Expected only PEM certificate blocks in '{0}'." -f $pemCertificateChainFilePath.FullName)
      }

      $body.Add('privateKeyPem', $pemPrivateKey)
      $body.Add('certChainPem', $pemCertificateChain)
    }
  }

  process {
    try {
      $body = ConvertTo-Json -InputObject @($body) -Depth 10

      if ($PSCmdlet.ShouldProcess($server, ("Replace '{0}' certificate" -f $CertificateType))) {
        $response = Invoke-RestMethod -Uri $restUri -Method Put -Headers $headers -Body $body -ErrorAction Stop
      }
    }
    catch {
      $record = $_
      $record.ErrorDetails = [System.Management.Automation.ErrorDetails]::new(("Could not confirm the certificate upload to '{0}': {1}" -f $Server, $record.Exception.Message))
      $PSCmdlet.ThrowTerminatingError($record)
    }
  }

  end {}
}