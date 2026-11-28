<#-- Gabarit commun à toutes les pages (login, mot de passe oublié, inscription, etc.) -->
<#macro registrationLayout bodyClass="" displayInfo=false displayMessage=true displayRequiredFields=false>
<!DOCTYPE html>
<html lang="<#if locale??>${locale.currentLanguageTag}<#else>fr</#if>">
<head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <meta name="robots" content="noindex, nofollow">
    <title>${msg("loginTitle",(realm.displayName!'MedLink'))}</title>
    <#if properties.styles?has_content>
        <#list properties.styles?split(' ') as style>
            <link href="${url.resourcesPath}/${style}" rel="stylesheet">
        </#list>
    </#if>
</head>
<body class="${bodyClass}">
<div class="shell">

    <aside class="brand">
        <div class="brand-topline">
            <img class="brand-logo" src="${url.resourcesPath}/img/logo.svg" alt="MedLink">
            <span class="secure-pill">
                <svg viewBox="0 0 20 20" aria-hidden="true"><path d="M10 2.2 16 4.7v4.6c0 3.8-2.5 6.8-6 8.5-3.5-1.7-6-4.7-6-8.5V4.7L10 2.2Z"/><path d="m7.4 9.9 1.7 1.7 3.7-4"/></svg>
                Espace sécurisé
            </span>
        </div>

        <div class="brand-copy">
            <span class="eyebrow">Le soin, simplement</span>
            <h2>Votre clinique,<br><em>toujours à portée.</em></h2>
            <p>Gérez vos rendez-vous et retrouvez votre parcours de soin dans un espace confidentiel.</p>
        </div>

        <div class="appointment-card" aria-hidden="true">
            <div class="appointment-head">
                <span class="appointment-icon">
                    <svg viewBox="0 0 24 24"><path d="M7 3v3M17 3v3M4 9h16M6.5 5h11A2.5 2.5 0 0 1 20 7.5v11A2.5 2.5 0 0 1 17.5 21h-11A2.5 2.5 0 0 1 4 18.5v-11A2.5 2.5 0 0 1 6.5 5Z"/></svg>
                </span>
                <span>Prochain rendez-vous</span>
                <span class="confirmed"><i></i> Confirmé</span>
            </div>
            <div class="appointment-body">
                <div class="date-tile"><strong>24</strong><span>MAI</span></div>
                <div class="appointment-details">
                    <strong>Consultation générale</strong>
                    <span>09:30 · Dr Sarah Ben Amor</span>
                    <small>Clinique MedLink · Lac 2</small>
                </div>
            </div>
        </div>

        <div class="trust-row">
            <span>Confidentialité médicale</span>
            <span>Support 7j/7</span>
            <span>Données protégées</span>
        </div>
    </aside>

    <main class="panel">
        <div class="panel-top">
            <span class="support-mark" aria-hidden="true">+</span>
            <strong>Assistance patient 7j/7</strong>
        </div>
        <div class="card">
            <header>
                <span class="form-eyebrow">ESPACE PATIENT</span>
                <h1><#nested "header"></h1>
                <p class="form-intro">Accédez à votre espace personnel et sécurisé.</p>
            </header>

            <#if displayMessage && message?has_content && (message.type != 'warning' || !isAppInitiatedAction??)>
                <div class="alert alert-${message.type}" role="alert">
                    ${kcSanitize(message.summary)?no_esc}
                </div>
            </#if>

            <#nested "form">

            <#if auth?has_content && auth.showTryAnotherWayLink()>
                <form id="kc-select-try-another-way-form" action="${url.loginAction}" method="post">
                    <input type="hidden" name="tryAnotherWay" value="on">
                    <a href="#" onclick="document.forms['kc-select-try-another-way-form'].submit();return false;">${msg("doTryAnotherWay")}</a>
                </form>
            </#if>

            <#if displayInfo>
                <div class="info"><#nested "info"></div>
            </#if>
        </div>

        <#if realm.internationalizationEnabled && locale?? && locale.supported?size gt 1>
            <nav class="locales" aria-label="Langue">
                <#list locale.supported as l>
                    <a href="${l.url}"<#if l.languageTag == locale.currentLanguageTag> aria-current="true"</#if>>${l.label}</a>
                </#list>
            </nav>
        </#if>
        <p class="legal">© 2026 MedLink Santé · Confidentialité médicale · Accès sécurisé</p>
    </main>

</div>
</body>
</html>
</#macro>
