param([string]$BaseUrl = 'http://127.0.0.1:5080')
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Net.Http

function Assert($Condition, [string]$Message) { if (-not $Condition) { throw "FAIL: $Message" }; Write-Host "PASS: $Message" -ForegroundColor Green }
function Get-EmailCode([string]$Email) {
    $mail = Invoke-RestMethod "$BaseUrl/api/dev/outbox" | Where-Object { $_.to -eq $Email } | Select-Object -First 1
    if (-not $mail) { throw "No dry-run email was created for $Email" }
    $match = [regex]::Match($mail.body, '(?<!\d)\d{6}(?!\d)')
    if (-not $match.Success) { throw "No six-digit code was found in the dry-run email for $Email" }
    return $match.Value
}
function Get-ResetToken([string]$Email) {
    $mail = Invoke-RestMethod "$BaseUrl/api/dev/outbox" | Where-Object { $_.to -eq $Email -and $_.subject -like '*reset*' } | Select-Object -First 1
    if (-not $mail) { throw "No password reset email was created for $Email" }
    $match = [regex]::Match($mail.body, 'https?://[^\s]+/#reset-password\?token=([A-Za-z0-9_-]+)')
    if (-not $match.Success) { throw "No reset link token was found in the email for $Email" }
    return $match.Groups[1].Value
}
function Get-SmsCode([string]$Phone) {
    $sms = Invoke-RestMethod "$BaseUrl/api/dev/sms-outbox" | Where-Object { $_.to -eq $Phone } | Select-Object -First 1
    if (-not $sms) { throw "No dry-run SMS was created for $Phone" }
    $match = [regex]::Match($sms.message, '(?<!\d)\d{6}(?!\d)')
    if (-not $match.Success) { throw "No six-digit code was found in the SMS for $Phone" }
    return $match.Value
}
function Verify-SmsCode([string]$Email,[string]$Phone) {
    $code = Get-SmsCode $Phone
    Invoke-RestMethod "$BaseUrl/api/auth/verify-email" -Method Post -Body (@{email=$Email;code=$code}|ConvertTo-Json) -ContentType 'application/json' | Out-Null
}
function Verify-EmailCode([string]$Email) {
    $code = Get-EmailCode $Email
    Invoke-RestMethod "$BaseUrl/api/auth/verify-email" -Method Post -Body (@{email=$Email;code=$code}|ConvertTo-Json) -ContentType 'application/json' | Out-Null
}
function Login-WithOtp([string]$Email,[string]$Password,$Session,[string]$Method = 'Email',[string]$Phone = '') {
    $loginResult = Invoke-RestMethod "$BaseUrl/api/auth/login" -Method Post -WebSession $Session -Body (@{email=$Email;password=$Password}|ConvertTo-Json) -ContentType 'application/json'
    if (-not $loginResult.otpRequired) { throw "Expected an email sign-in code for $Email" }
    $code = if ($Method -eq 'SMS') { Get-SmsCode $Phone } else { Get-EmailCode $Email }
    Invoke-RestMethod "$BaseUrl/api/auth/verify-login-otp" -Method Post -WebSession $Session -Body (@{email=$Email;code=$code}|ConvertTo-Json) -ContentType 'application/json' | Out-Null
}
$base = [uri]$BaseUrl
$admin = New-Object Microsoft.PowerShell.Commands.WebRequestSession
$cars = Invoke-RestMethod "$BaseUrl/api/vehicles"
Assert ($cars.Count -ge 5) 'public vehicle catalog returns database records'
$adminCsrf = Invoke-RestMethod "$BaseUrl/api/csrf" -WebSession $admin
$headers = @{ 'X-CSRF-TOKEN' = $adminCsrf.token }
try { Invoke-RestMethod "$BaseUrl/api/auth/login" -Method Post -WebSession $admin -Body (@{email='not-a-user@example.test';password='incorrect'}|ConvertTo-Json) -ContentType 'application/json' | Out-Null } catch { Assert ($_.Exception.Response.StatusCode.value__ -eq 400) 'invalid credentials are rejected' }
$lockedEmail = "lockout-$([guid]::NewGuid().ToString('N').Substring(0,10))@example.test"
$lockedAccount = @{name='Lockout Check';email=$lockedEmail;phone='09171234567';address='Manila';license='LOCKOUT123';expiry='2099-12-31';accountType='Renter';password='LockoutCheck123!';confirm='LockoutCheck123!';privacy=$true}|ConvertTo-Json
Invoke-RestMethod "$BaseUrl/api/auth/register" -Method Post -Body $lockedAccount -ContentType 'application/json' | Out-Null
Verify-EmailCode $lockedEmail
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
$payload = @{ name='Smoke Customer';email=$email;phone='09171234567';accountType='Renter';password='SmokeCustomer123!';confirm='SmokeCustomer123!';privacy=$true } | ConvertTo-Json
Invoke-RestMethod "$BaseUrl/api/auth/register" -Method Post -WebSession $customer -Body $payload -ContentType 'application/json' | Out-Null
Verify-EmailCode $email
$badPhone = @{ name='Bad Phone';email="badphone-$([guid]::NewGuid().ToString('N').Substring(0,8))@example.test";phone='0917123456';address='Manila';license='BADPHONE1';expiry='2099-12-31';password='GoodPass123!';confirm='GoodPass123!';privacy=$true } | ConvertTo-Json
try { Invoke-RestMethod "$BaseUrl/api/auth/register" -Method Post -Body $badPhone -ContentType 'application/json' | Out-Null; throw 'Invalid mobile unexpectedly registered.' } catch { Assert ($_.Exception.Response.StatusCode.value__ -eq 400) 'registration rejects a non-11-digit mobile number' }
try { Invoke-RestMethod "$BaseUrl/api/auth/register" -Method Post -WebSession $customer -Body $payload -ContentType 'application/json' | Out-Null; throw 'Duplicate registration unexpectedly succeeded.' } catch { Assert ($_.Exception.Response.StatusCode.value__ -eq 409) 'duplicate email registration is rejected' }
$forgot = @{email=$email}|ConvertTo-Json
Invoke-RestMethod "$BaseUrl/api/auth/forgot-password" -Method Post -Body $forgot -ContentType 'application/json' | Out-Null
$resetToken = Get-ResetToken $email
$resetBody = @{token=$resetToken;password='SmokeReset123!';confirm='SmokeReset123!'}|ConvertTo-Json
$resetResult = Invoke-RestMethod "$BaseUrl/api/auth/reset-password" -Method Post -Body $resetBody -ContentType 'application/json'
Assert ($resetResult.message -like '*updated*') 'password recovery accepts the emailed single-use reset link'
Login-WithOtp $email 'SmokeReset123!' $customer
$csrf = Invoke-RestMethod "$BaseUrl/api/csrf" -WebSession $customer
$headers = @{ 'X-CSRF-TOKEN' = $csrf.token }
$profileSetup = @{name='Smoke Customer';email=$email;phone='09171234567';address='Manila';license='TESTLIC123';licenseExpiry='2099-12-31'}|ConvertTo-Json
Invoke-RestMethod "$BaseUrl/api/profile" -Method Put -WebSession $customer -Headers $headers -Body $profileSetup -ContentType 'application/json' | Out-Null
Assert ((Invoke-RestMethod "$BaseUrl/api/profile" -WebSession $customer).license -eq 'TESTLIC123') 'renter can complete driver license details after registration'
$ownerSession = New-Object Microsoft.PowerShell.Commands.WebRequestSession
$ownerEmail = "owner-$([guid]::NewGuid().ToString('N').Substring(0,10))@example.test"
$ownerPassword = 'SmokeOwner123!'
$ownerPayload = @{name='Smoke Owner';email=$ownerEmail;phone='09171234567';address='Manila';governmentId='PASSPORT-SMOKE-22';accountType='CarOwner';verificationMethod='SMS';password=$ownerPassword;confirm=$ownerPassword;privacy=$true}|ConvertTo-Json
Invoke-RestMethod "$BaseUrl/api/auth/register" -Method Post -Body $ownerPayload -ContentType 'application/json' | Out-Null
Verify-SmsCode $ownerEmail '09171234567'
Login-WithOtp $ownerEmail $ownerPassword $ownerSession 'SMS' '09171234567'
$ownerCsrf = Invoke-RestMethod "$BaseUrl/api/csrf" -WebSession $ownerSession
$ownerHeaders = @{ 'X-CSRF-TOKEN' = $ownerCsrf.token }
$plate = 'SMK-' + [guid]::NewGuid().ToString('N').Substring(0,8).ToUpperInvariant()
$ownerVehicle = @{make='Honda';model='Smoke';type='Sedan';plate=$plate;seats=5;transmission='Automatic';fuel='Gasoline';rate=1500;description='Smoke listing';photo='https://example.test/car.jpg';status='Active';year=2024;location='Manila';photos=''}|ConvertTo-Json
$ownerCar = Invoke-RestMethod "$BaseUrl/api/owner/vehicles" -Method Post -WebSession $ownerSession -Headers $ownerHeaders -Body $ownerVehicle -ContentType 'application/json'
Assert ($ownerCar.id -gt 0) 'car owner can create an owned vehicle listing'
$ownerSummary = Invoke-RestMethod "$BaseUrl/api/owner/summary" -WebSession $ownerSession
Assert ($ownerSummary.listedVehicles -eq 1) 'owner dashboard summary is scoped to owned vehicles'
$disablePlate = 'SMKD-' + [guid]::NewGuid().ToString('N').Substring(0,8).ToUpperInvariant()
$disableVehicle = @{make='Toyota';model='Disable Smoke';type='Sedan';plate=$disablePlate;seats=5;transmission='Automatic';fuel='Gasoline';rate=1200;description='';photo='';status='Active';year=2024;location='Manila';photos=''}|ConvertTo-Json
$disableCar = Invoke-RestMethod "$BaseUrl/api/owner/vehicles" -Method Post -WebSession $ownerSession -Headers $ownerHeaders -Body $disableVehicle -ContentType 'application/json'
Invoke-RestMethod "$BaseUrl/api/owner/vehicles/$($disableCar.id)" -Method Delete -WebSession $ownerSession -Headers $ownerHeaders | Out-Null
Assert ((Invoke-RestMethod "$BaseUrl/api/owner/vehicles" -WebSession $ownerSession | Where-Object { $_.id -eq $disableCar.id }).status -eq 'Inactive') 'owner can safely disable a vehicle listing'
try { Invoke-RestMethod "$BaseUrl/api/admin/summary" -WebSession $ownerSession | Out-Null; throw 'Car owner reached administrator endpoint.' } catch { Assert ($_.Exception.Response.StatusCode.value__ -eq 403) 'administrator routes reject owner accounts' }
$favorite = @{favorite=$true}|ConvertTo-Json
Invoke-RestMethod "$BaseUrl/api/member/favorites/$($ownerCar.id)" -Method Post -WebSession $customer -Headers $headers -Body $favorite -ContentType 'application/json' | Out-Null
Assert ((Invoke-RestMethod "$BaseUrl/api/member/favorites" -WebSession $customer).Count -eq 1) 'renter can save a vehicle favorite'
$ownerPickup = (Get-Date).Date.AddDays(12).ToString('yyyy-MM-dd'); $ownerReturn = (Get-Date).Date.AddDays(13).ToString('yyyy-MM-dd')
$ownerBookingBody = @{vehicleId=$ownerCar.id;pickup=$ownerPickup;return=$ownerReturn;remarks='Owner flow smoke'}|ConvertTo-Json
$ownerBooking = Invoke-RestMethod "$BaseUrl/api/reservations" -Method Post -WebSession $customer -Headers $headers -Body $ownerBookingBody -ContentType 'application/json'
$pending = Invoke-RestMethod "$BaseUrl/api/owner/reservations" -WebSession $ownerSession
Assert (@($pending | Where-Object { $_.id -eq $ownerBooking.id }).Count -eq 1) 'owner sees reservations for owned vehicles'
$accept = @{value='Confirmed';reason='Owner smoke acceptance'}|ConvertTo-Json
Invoke-RestMethod "$BaseUrl/api/owner/reservations/$($ownerBooking.id)/status" -Method Post -WebSession $ownerSession -Headers $ownerHeaders -Body $accept -ContentType 'application/json' | Out-Null
$gcash = @{reference='GCASH-SMOKE-0001'}|ConvertTo-Json
Invoke-RestMethod "$BaseUrl/api/reservations/$($ownerBooking.id)/gcash-reference" -Method Post -WebSession $customer -Headers $headers -Body $gcash -ContentType 'application/json' | Out-Null
Assert ((Invoke-RestMethod "$BaseUrl/api/payments" -WebSession $customer).Count -eq 1) 'renter GCash reference is stored against the confirmed booking'
Assert ((Invoke-RestMethod "$BaseUrl/api/owner/payments" -WebSession $ownerSession).Count -eq 1) 'owner earnings view lists submitted payment references'
$adminHeaders = @{ 'X-CSRF-TOKEN' = $adminCsrf.token }
$paymentRows = @(Invoke-RestMethod "$BaseUrl/api/admin/payments" -WebSession $admin)
$reviewBody = @{status='Paid'}|ConvertTo-Json
Invoke-RestMethod "$BaseUrl/api/admin/payments/$($paymentRows[0].id)/status" -Method Patch -WebSession $admin -Headers $adminHeaders -Body $reviewBody -ContentType 'application/json' | Out-Null
Assert ((Invoke-RestMethod "$BaseUrl/api/payments" -WebSession $customer)[0].status -eq 'Paid') 'administrator can manually confirm a checked GCash transfer'
$msg = @{body='Hello, I will arrive at the pickup location on time.'}|ConvertTo-Json
Invoke-RestMethod "$BaseUrl/api/member/messages/$($ownerBooking.id)" -Method Post -WebSession $customer -Headers $headers -Body $msg -ContentType 'application/json' | Out-Null
Assert ((Invoke-RestMethod "$BaseUrl/api/member/messages/$($ownerBooking.id)" -WebSession $ownerSession).Count -eq 1) 'renter and owner can exchange booking messages'
Assert ((Invoke-RestMethod "$BaseUrl/api/member/notifications" -WebSession $ownerSession).Count -ge 2) 'owner receives booking and message notifications'
$ongoing = @{value='Ongoing';reason='Smoke rental started'}|ConvertTo-Json
Invoke-RestMethod "$BaseUrl/api/owner/reservations/$($ownerBooking.id)/status" -Method Post -WebSession $ownerSession -Headers $ownerHeaders -Body $ongoing -ContentType 'application/json' | Out-Null
$complete = @{value='Completed';reason='Smoke rental complete'}|ConvertTo-Json
Invoke-RestMethod "$BaseUrl/api/owner/reservations/$($ownerBooking.id)/status" -Method Post -WebSession $ownerSession -Headers $ownerHeaders -Body $complete -ContentType 'application/json' | Out-Null
$renterReview = @{rating=5;comment='Great communication and a clean, reliable vehicle.'}|ConvertTo-Json
Invoke-RestMethod "$BaseUrl/api/reservations/$($ownerBooking.id)/reviews" -Method Post -WebSession $customer -Headers $headers -Body $renterReview -ContentType 'application/json' | Out-Null
$ownerReview = @{rating=4;comment='Renter was on time and returned the car in good condition.'}|ConvertTo-Json
Invoke-RestMethod "$BaseUrl/api/reservations/$($ownerBooking.id)/reviews" -Method Post -WebSession $ownerSession -Headers $ownerHeaders -Body $ownerReview -ContentType 'application/json' | Out-Null
$renterId = (Invoke-RestMethod "$BaseUrl/api/auth/me" -WebSession $customer).id
$ownerId = (Invoke-RestMethod "$BaseUrl/api/auth/me" -WebSession $ownerSession).id
Assert ((Invoke-RestMethod "$BaseUrl/api/reviews/$ownerId").reviewCount -eq 1) 'renter review appears on the owner public profile with calculated rating'
Assert ((Invoke-RestMethod "$BaseUrl/api/reviews/$renterId").reviewCount -eq 1) 'owner review appears on the renter public profile with calculated rating'
try { Invoke-RestMethod "$BaseUrl/api/reservations/$($ownerBooking.id)/reviews" -Method Post -WebSession $customer -Headers $headers -Body $renterReview -ContentType 'application/json' | Out-Null; throw 'Duplicate review unexpectedly succeeded.' } catch { Assert ($_.Exception.Response.StatusCode.value__ -eq 409) 'each party can review a completed booking only once' }
$moderateRows = @(Invoke-RestMethod "$BaseUrl/api/admin/reviews" -WebSession $admin)
$reviewId = ($moderateRows | Where-Object { $_.reservationId -eq $ownerBooking.id -and $_.reviewerId -eq $renterId } | Select-Object -First 1).id
Invoke-RestMethod "$BaseUrl/api/admin/reviews/$reviewId/moderation" -Method Patch -WebSession $admin -Headers $adminHeaders -Body (@{status='Hidden'}|ConvertTo-Json) -ContentType 'application/json' | Out-Null
Assert ((Invoke-RestMethod "$BaseUrl/api/reviews/$ownerId").reviewCount -eq 0) 'administrator can hide a review from public display'
Invoke-RestMethod "$BaseUrl/api/admin/reviews/$reviewId/moderation" -Method Patch -WebSession $admin -Headers $adminHeaders -Body (@{status='Visible'}|ConvertTo-Json) -ContentType 'application/json' | Out-Null
try { Invoke-RestMethod "$BaseUrl/api/admin/summary" -WebSession $customer | Out-Null; throw 'Customer reached administrator endpoint.' } catch { Assert ($_.Exception.Response.StatusCode.value__ -eq 403) 'administrator routes reject customer accounts' }
$headers = @{ 'X-CSRF-TOKEN' = $adminCsrf.token }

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
$concurrentBooking = $bookings | Where-Object { $_.remarks -eq 'Concurrency smoke test' } | Select-Object -First 1
Assert ($bookings.Count -eq 2 -and $concurrentBooking.days -eq 2 -and $concurrentBooking.reference.StartsWith('ED-')) 'booking stores inclusive days and a unique public reference'
$id = $concurrentBooking.id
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
Assert ($managed.profile.license -eq 'TESTLIC123' -and $managed.reservations.Count -eq 2) 'administrator can view customer license and reservation history'
$edit = @{name='Smoke Customer Updated';email=$email;phone='09171234567';address='Updated Manila';license='TESTLIC123';licenseExpiry='2099-12-31'} | ConvertTo-Json
Invoke-RestMethod "$BaseUrl/api/admin/customers/$managedId" -Method Put -WebSession $admin -Headers $headers -Body $edit -ContentType 'application/json' | Out-Null
Assert ((Invoke-RestMethod "$BaseUrl/api/admin/customers/$managedId" -WebSession $admin).profile.name -eq 'Smoke Customer Updated') 'administrator can update a customer profile'
$temp = Invoke-RestMethod "$BaseUrl/api/admin/customers/$managedId/reset-password" -Method Post -WebSession $admin -Headers $headers -Body '{}' -ContentType 'application/json'
Assert ($temp.temporaryPassword.Length -ge 8) 'administrator password reset returns a one-time temporary password'
$logoutBody = '{}' 
Invoke-RestMethod "$BaseUrl/api/auth/logout" -Method Post -WebSession $customer -Headers @{ 'X-CSRF-TOKEN'=$csrf.token } -Body $logoutBody -ContentType 'application/json' | Out-Null
$tempLogin = @{email=$email;password=$temp.temporaryPassword}|ConvertTo-Json
Login-WithOtp $email $temp.temporaryPassword $customer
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

