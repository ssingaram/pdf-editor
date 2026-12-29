# Connecting OneDrive and Google Drive

PDF Editor signs in to your cloud accounts through your browser. Microsoft and Google only
allow that for apps that are registered with them, so the app has to be registered once with
each service you use. It is free and is done once, not once per device.

## 1. OneDrive (personal accounts)

1. Go to https://entra.microsoft.com and sign in with your Microsoft account. If Microsoft says
   you have no directory, create a free Azure account first (https://azure.microsoft.com/free).
2. **App registrations** → **New registration**.
3. Name: `PDF Editor`. Supported account types: **Personal Microsoft accounts only**.
4. Redirect URI: choose **Public client/native (mobile & desktop)** and enter `http://localhost`.
5. **Register**, then copy the **Application (client) ID**.

## 2. Google Drive

1. Go to https://console.cloud.google.com and create a project, e.g. `PDF Editor`.
2. **APIs & Services** → **Library** → **Google Drive API** → **Enable**.
3. **Google Auth Platform** → **Get started**: app name `PDF Editor`, your e-mail address,
   audience **External**.
4. **Audience** → **Test users** → add each Google address you want to connect.
5. **Clients** → **Create client** → type **Desktop app** (also for Android and Mac).
   Copy the **Client ID** and **Client secret**.

While the project's status is *Testing*, Google ends each sign-in after 7 days and the app asks
you to sign in again. **Audience** → **Publish app** removes that limit if Google offers it for
your project. Google shows a warning that it hasn't verified the app: that is expected for your
own app.

## 3. Give the values to the app

**For every device at once (recommended):** GitHub → this repository → **Settings** →
**Secrets and variables** → **Actions** → **New repository secret**. Add:

| Name | Value |
|---|---|
| `ONEDRIVE_CLIENT_ID` | Application (client) ID from step 1 |
| `GOOGLE_CLIENT_ID` | Client ID from step 2 |
| `GOOGLE_CLIENT_SECRET` | Client secret from step 2 |

The next build includes them. They identify the app, not you, and give no access to your files,
but they can be read out of the published apps. Don't write them into the code.

**Or on one device:** cloud button → **Cloud accounts…** → **App registration**.

## 4. Connect

Cloud button → **Connect OneDrive…** or **Connect Google Drive…**, sign in in the browser, go
back to the app and pick a file. **Save** writes it back.

Sign-ins are stored in the device's protected store (Windows Credential Manager/DPAPI, macOS
Keychain, Android Keystore). **Disconnect** under *Cloud accounts* removes them.

iCloud Drive can't be connected this way. It works through its folder on a Mac.
