<#import "template.ftl" as layout>
<@layout.registrationLayout bodyClass="login-page" displayMessage=!messagesPerField.existsError('username','password') displayInfo=(realm.password && realm.registrationAllowed && !registrationDisabled??); section>

    <#if section = "header">
        ${msg("loginAccountTitle")}

    <#elseif section = "form">
        <#if realm.password>
            <form id="kc-form-login" action="${url.loginAction}" method="post" onsubmit="login.disabled = true; return true;">

                <#if !usernameHidden??>
                    <div class="field">
                        <label for="username">
                            <#if !realm.loginWithEmailAllowed>${msg("username")}
                            <#elseif !realm.registrationEmailAsUsername>${msg("usernameOrEmail")}
                            <#else>${msg("email")}</#if>
                        </label>
                        <input id="username" name="username" type="text" tabindex="1" placeholder="nom@exemple.com"
                               value="${(login.username!'')}" autofocus autocomplete="username"
                               aria-invalid="<#if messagesPerField.existsError('username','password')>true</#if>">
                    </div>
                </#if>

                <div class="field">
                    <label for="password">${msg("password")}</label>
                    <div class="password">
                        <input id="password" name="password" type="password" tabindex="2" placeholder="Votre mot de passe"
                               autocomplete="current-password"
                               aria-invalid="<#if messagesPerField.existsError('username','password')>true</#if>">
                        <button type="button" id="toggle-password" class="toggle" aria-pressed="false" tabindex="3">Afficher</button>
                    </div>
                    <#if messagesPerField.existsError('username','password')>
                        <span class="field-error" role="alert">${kcSanitize(messagesPerField.getFirstError('username','password'))?no_esc}</span>
                    </#if>
                </div>

                <div class="row">
                    <#if realm.rememberMe && !usernameHidden??>
                        <label class="check" for="rememberMe">
                            <input id="rememberMe" name="rememberMe" type="checkbox" tabindex="4"<#if login.rememberMe??> checked</#if>>
                            ${msg("rememberMe")}
                        </label>
                    <#else>
                        <span></span>
                    </#if>
                    <#if realm.resetPasswordAllowed>
                        <a tabindex="5" href="${url.loginResetCredentialsUrl}">${msg("doForgotPassword")}</a>
                    </#if>
                </div>

                <input type="hidden" id="id-hidden-input" name="credentialId"<#if auth.selectedCredential?has_content> value="${auth.selectedCredential}"</#if>>
                <button id="kc-login" name="login" type="submit" tabindex="6">${msg("doLogIn")}</button>
            </form>

            <script>
                (function () {
                    var btn = document.getElementById('toggle-password');
                    var input = document.getElementById('password');
                    if (!btn || !input) return;
                    btn.addEventListener('click', function () {
                        var show = input.type === 'password';
                        input.type = show ? 'text' : 'password';
                        btn.textContent = show ? 'Masquer' : 'Afficher';
                        btn.setAttribute('aria-pressed', show);
                    });
                })();
            </script>
        </#if>

    <#elseif section = "info">
        <#if realm.password && realm.registrationAllowed && !registrationDisabled??>
            ${msg("noAccount")} <a tabindex="7" href="${url.registrationUrl}">${msg("doRegister")}</a>
        </#if>
    </#if>

</@layout.registrationLayout>
