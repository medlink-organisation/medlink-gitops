<#import "template.ftl" as layout>
<@layout.registrationLayout bodyClass="reset-page" displayInfo=true displayMessage=!messagesPerField.existsError('username'); section>

    <#if section = "header">
        ${msg("emailForgotTitle")}

    <#elseif section = "form">
        <form id="kc-reset-password-form" action="${url.loginAction}" method="post">
            <div class="field">
                <label for="username">
                    <#if !realm.loginWithEmailAllowed>${msg("username")}
                    <#elseif !realm.registrationEmailAsUsername>${msg("usernameOrEmail")}
                    <#else>${msg("email")}</#if>
                </label>
                <input id="username" name="username" type="text" autofocus placeholder="nom@exemple.com"
                       value="${(auth.attemptedUsername!'')}"
                       aria-invalid="<#if messagesPerField.existsError('username')>true</#if>">
                <#if messagesPerField.existsError('username')>
                    <span class="field-error" role="alert">${kcSanitize(messagesPerField.get('username'))?no_esc}</span>
                </#if>
            </div>

            <button type="submit">${msg("doSubmit")}</button>
            <p class="back"><a href="${url.loginUrl}">${msg("backToLogin")}</a></p>
        </form>

    <#elseif section = "info">
        <#if realm.duplicateEmailsAllowed>
            ${msg("emailInstructionUsername")}
        <#else>
            ${msg("emailInstruction")}
        </#if>
    </#if>

</@layout.registrationLayout>
