param([string]$BaseUrl = 'http://127.0.0.1:5080')
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Net.Http

function Assert($Condition, [string]$Message) { if (-not $Condition) { throw "FAIL: $Message" }; Write-Host "PASS: $Message" -ForegroundColor Green }
$base = [uri]$BaseUrl
$admin = New-Object Microsoft.PowerShell.Commands.WebRequestSession
$cars = Invoke-RestMethod "$BaseUrl/api/vehicles"
Assert ($cars.Count -ge 5) 'public vehicle catalog returns database records'
$adminCsrf = Invoke-RestMethod "$BaseUrl/api/csrf" -WebSession $admin
$headers = @{ 'X-CSRF-TOKEN' = $adminCsrf.token }
try { Invoke-RestMethod "$BaseUrl/api/auth/login" -Method Post -WebSession $admin -Body (@{email='not-a-user@example.test';password='incorrect'}|ConvertTo-Json) -ContentType 'application/json' | Out-Null } catch { Assert ($_.Exception.Response.StatusCode.value__ -eq 400) 'invalid credentials are rejected' }
$lockedEmail = "lockout-$([guid]::NewGuid().ToString('N').Substring(0,10))@example.test"
$lockedAccount = @{name='Lockout Check';email=$lockedEmail;phone='09171234567';address='Manila';license='LOCKOUT123';expiry='2099-12-31';password='LockoutCheck123!';confirm='LockoutCheck123!';privacy=$true}|ConvertTo-Json
Invoke-RestMethod "$BaseUrl/api/auth/register" -Method Post -Body $lockedAccount -ContentType 'application/json' | Out-Null
1..5 | ForEach-Object { try { Invoke-RestMethod "$BaseUrl/api/auth/login" -Method Post -Body (@{email=$lockedEmail;password='wrong-password'}|ConvertTo-Json) -ContentType 'application/json' | Out-Null } catch { } }
try { Invoke-RestMethod "$BaseUrl/api/auth/login" -Method Post -Body (@{email=$lockedEmail;password='LockoutCheck123!'}|ConvertTo-Json) -ContentType 'application/json' | Out-Null; throw 'Locked account unexpectedly signed in.' } catch { Assert ($_.Exception.Response.StatusCode.value__ -eq 400) 'five failed sign-ins activate account lockout' }
$adminLogin = @{ email = $env:EASEDRIVE_ADMIN_EMAIL; password = $env:EASEDRIVE_ADMIN_PASSWORD } | ConvertTo-Json
Invoke-RestMethod "$BaseUrl/api/auth/login" -Method Post -WebSession $admin -Body $adminLogin -ContentType 'application/json' | Out-Null
$adminCsrf = Invoke-RestMethod "$BaseUrl/api/csrf" -WebSession $admin
$headers = @{ 'X-CSRF-TOKEN' = $adminCsrf.token }
$summary = Invoke-RestMethod "$BaseUrl/api/admin/summary" -WebSession $admin
Assert ($null -ne $summary.vehicles) 'administrator can open the dashboard'

$customer = New-Object Microsoft.PowerShell.Commands.WebRequestSession
$email = "smoke-$([guid]::NewGuid().ToString('N').Substring(0,10))@example.test"
$payload = @{ name='Smoke Customer';email=$email;phone='09171234567';address='Manila';license='TESTLIC123';expiry='2099-12-31';password='SmokeCustomer123!';confirm='SmokeCustomer123!';privacy=$true } | ConvertTo-Json
Invoke-RestMethod "$BaseUrl/api/auth/register" -Method Post -WebSession $customer -Body $payload -ContentType 'application/json' | Out-Null
$badPhone = @{ name='Bad Phone';email="badphone-$([guid]::NewGuid().ToString('N').Substring(0,8))@example.test";phone='0917123456';address='Manila';license='BADPHONE1';expiry='2099-12-31';password='GoodPass123!';confirm='GoodPass123!';privacy=$true } | ConvertTo-Json
try { Invoke-RestMethod "$BaseUrl/api/auth/register" -Method Post -Body $badPhone -ContentType 'application/json' | Out-Null; throw 'Invalid mobile unexpectedly registered.' } catch { Assert ($_.Exception.Response.StatusCode.value__ -eq 400) 'registration rejects a non-11-digit mobile number' }
try { Invoke-RestMethod "$BaseUrl/api/auth/register" -Method Post -WebSession $customer -Body $payload -ContentType 'application/json' | Out-Null; throw 'Duplicate registration unexpectedly succeeded.' } catch { Assert ($_.Exception.Response.StatusCode.value__ -eq 409) 'duplicate email registration is rejected' }
$login = @{email=$email;password='SmokeCustomer123!'}|ConvertTo-Json
Invoke-RestMethod "$BaseUrl/api/auth/login" -Method Post -WebSession $customer -Body $login -ContentType 'application/json' | Out-Null
$csrf = Invoke-RestMethod "$BaseUrl/api/csrf" -WebSession $customer
try { Invoke-RestMethod "$BaseUrl/api/admin/summary" -WebSession $customer | Out-Null; throw 'Customer reached administrator endpoint.' } catch { Assert ($_.Exception.Response.StatusCode.value__ -eq 403) 'administrator routes reject customer accounts' }

$handler = [System.Net.Http.HttpClientHandler]::new(); $handler.CookieContainer = [System.Net.CookieContainer]::new()
foreach ($cookie in $customer.Cookies.GetCookies($base)) { $handler.CookieContainer.Add($base, $cookie) }
$client = [System.Net.Http.HttpClient]::new($handler); $client.BaseAddress = $base; $client.DefaultRequestHeaders.Add('X-CSRF-TOKEN', $csrf.token)
$pickup = (Get-Date).Date.AddDays(5).ToString('yyyy-MM-dd'); $return = (Get-Date).Date.AddDays(6).ToString('yyyy-MM-dd')
$body = @{vehicleId=$cars[0].id;pickup=$pickup;return=$return;remarks='Concurrency smoke test'} | ConvertTo-Json -Compress
$tasks = [System.Collections.Generic.List[System.Threading.Tasks.Task[System.Net.Http.HttpResponseMessage]]]::new()
1..20 | ForEach-Object { $content = [System.Net.Http.StringContent]::new($body,[System.Text.Encoding]::UTF8,'application/json'); $tasks.Add($client.PostAsync('/api/reservations',$content)) }
$responses = [System.Threading.Tasks.Task]::WhenAll($tasks).GetAwaiter().GetResult()
$success = @($responses | Where-Object { [int]$_.StatusCode -eq 200 }).Count
$conflicts = @($responses | Where-Object { [int]$_.StatusCode -eq 409 }).Count
Write-Host "Concurrent responses: success=$success conflict=$conflicts other=$(@($responses | Where-Object { [int]$_.StatusCode -ne 200 -and [int]$_.StatusCode -ne 409 }).Count) statuses=$((@($responses | ForEach-Object { [int]$_.StatusCode }) | Group-Object | ForEach-Object { "$($_.Name):$($_.Count)" }) -join ', ')"
Assert ($success -eq 1 -and $conflicts -eq 19) '20 overlapping requests produce exactly one booking and 19 conflicts'
$bookings = Invoke-RestMethod "$BaseUrl/api/reservations/mine" -WebSession $customer
Assert ($bookings.Count -eq 1 -and $bookings[0].days -eq 2 -and $bookings[0].reference.StartsWith('ED-')) 'booking stores inclusive days and a unique public reference'
$id = $bookings[0].id
foreach ($status in @('Confirmed','Ongoing','Completed')) {
    $statusBody = @{value=$status;reason='Smoke lifecycle check'} | ConvertTo-Json
    Invoke-RestMethod "$BaseUrl/api/admin/reservations/$id/status" -Method Post -WebSession $admin -Headers $headers -Body $statusBody -ContentType 'application/json' | Out-Null
}
$detail = Invoke-RestMethod "$BaseUrl/api/reservations/$id" -WebSession $customer
Assert ($detail.reservation.status -eq 'Completed' -and $detail.history.Count -eq 4) 'reservation lifecycle writes status history through completion'
$report = Invoke-RestMethod "$BaseUrl/api/admin/reports" -WebSession $admin
Assert ($report.count -ge 1 -and $report.total -gt 0) 'administrator report totals completed rental amounts'
$csv = Invoke-RestMethod "$BaseUrl/api/admin/reports.csv" -WebSession $admin
Assert ($csv.Contains($bookings[0].reference) -and $csv.Contains('Daily rate')) 'CSV export contains reservation and rate columns'
$customers = Invoke-RestMethod "$BaseUrl/api/admin/customers?q=$email&page=1" -WebSession $admin
$managedId = ($customers | Where-Object { $_.email -eq $email } | Select-Object -First 1).id
Assert ($managedId -gt 0) 'administrator can search customers by email'
$managed = Invoke-RestMethod "$BaseUrl/api/admin/customers/$managedId" -WebSession $admin
Assert ($managed.profile.license -eq 'TESTLIC123' -and $managed.reservations.Count -eq 1) 'administrator can view customer license and reservation history'
$edit = @{name='Smoke Customer Updated';email=$email;phone='09171234567';address='Updated Manila';license='TESTLIC123';licenseExpiry='2099-12-31'} | ConvertTo-Json
Invoke-RestMethod "$BaseUrl/api/admin/customers/$managedId" -Method Put -WebSession $admin -Headers $headers -Body $edit -ContentType 'application/json' | Out-Null
Assert ((Invoke-RestMethod "$BaseUrl/api/admin/customers/$managedId" -WebSession $admin).profile.name -eq 'Smoke Customer Updated') 'administrator can update a customer profile'
$temp = Invoke-RestMethod "$BaseUrl/api/admin/customers/$managedId/reset-password" -Method Post -WebSession $admin -Headers $headers -Body '{}' -ContentType 'application/json'
Assert ($temp.temporaryPassword.Length -ge 8) 'administrator password reset returns a one-time temporary password'
$logoutBody = '{}' 
Invoke-RestMethod "$BaseUrl/api/auth/logout" -Method Post -WebSession $customer -Headers @{ 'X-CSRF-TOKEN'=$csrf.token } -Body $logoutBody -ContentType 'application/json' | Out-Null
$tempLogin = @{email=$email;password=$temp.temporaryPassword}|ConvertTo-Json
Invoke-RestMethod "$BaseUrl/api/auth/login" -Method Post -WebSession $customer -Body $tempLogin -ContentType 'application/json' | Out-Null
$me = Invoke-RestMethod "$BaseUrl/api/auth/me" -WebSession $customer
Assert ($me.mustChangePassword) 'temporary password requires a password change'
$customerCsrf = Invoke-RestMethod "$BaseUrl/api/csrf" -WebSession $customer
$changed = @{current=$temp.temporaryPassword;next='UpdatedSmoke123!';confirm='UpdatedSmoke123!'} | ConvertTo-Json
Invoke-RestMethod "$BaseUrl/api/auth/change-password" -Method Post -WebSession $customer -Headers @{ 'X-CSRF-TOKEN'=$customerCsrf.token } -Body $changed -ContentType 'application/json' | Out-Null
Assert (-not (Invoke-RestMethod "$BaseUrl/api/auth/me" -WebSession $customer).mustChangePassword) 'temporary password change clears forced-change flag'
$deactivate = @{status='Deactivated'} | ConvertTo-Json
Invoke-RestMethod "$BaseUrl/api/admin/customers/$managedId/status" -Method Patch -WebSession $admin -Headers $headers -Body $deactivate -ContentType 'application/json' | Out-Null
try { Invoke-RestMethod "$BaseUrl/api/profile" -WebSession $customer | Out-Null; throw 'Deactivated account still accessed profile.' } catch { Assert ($_.Exception.Response.StatusCode.value__ -eq 401) 'deactivation invalidates an active customer session' }
Invoke-RestMethod "$BaseUrl/api/admin/customers/$managedId/status" -Method Patch -WebSession $admin -Headers $headers -Body (@{status='Active'}|ConvertTo-Json) -ContentType 'application/json' | Out-Null
$audits = Invoke-RestMethod "$BaseUrl/api/admin/audit" -WebSession $admin
Assert (@($audits | Where-Object { $_.entityId -eq "$managedId" -and $_.action -eq 'PASSWORD_RESET' }).Count -ge 1) 'customer reset and status changes are audited'
$newAdminEmail = "new-admin-$([guid]::NewGuid().ToString('N').Substring(0,8))@example.test"
$newAdminBody = @{name='Provisioned Administrator';email=$newAdminEmail;password='NewAdmin123!'} | ConvertTo-Json
Invoke-RestMethod "$BaseUrl/api/admin/admins" -Method Post -WebSession $admin -Headers $headers -Body $newAdminBody -ContentType 'application/json' | Out-Null
$audits = Invoke-RestMethod "$BaseUrl/api/admin/audit" -WebSession $admin
Assert (@($audits | Where-Object { $_.entityId -eq $newAdminEmail -and $_.entity -eq 'Administrator' }).Count -ge 1) 'administrator creation is recorded in the audit log'
$client.Dispose(); $handler.Dispose()
Write-Host 'Smoke suite completed.' -ForegroundColor Cyan

