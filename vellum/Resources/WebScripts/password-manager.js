(function () {
    if (window.__vellumPasswordManagerInstalled) {
        return;
    }
    try {
        Object.defineProperty(window, "__vellumPasswordManagerInstalled", {
            value: true,
            enumerable: false,
            configurable: true
        });
    } catch (_) {}

    const hasBridge = window.__vellumBridge && typeof window.__vellumBridge.postMessage === "function";
    const webkitHandler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.passwordManager;
    if (!hasBridge && !webkitHandler) {
        return;
    }

    let activeField = null;
    let blurTimeout = null;
    let overlayKeyboardNavigationState = {
        active: false
    };

    function send(payload) {
        try {
            const serialized = JSON.stringify(payload);
            if (window.__vellumBridge && typeof window.__vellumBridge.postMessage === "function") {
                window.__vellumBridge.postMessage("passwordManager", serialized);
            } else if (webkitHandler) {
                webkitHandler.postMessage(serialized);
            }
        } catch (error) {}
    }

    function ensureFieldID(element) {
        if (!element) {
            return null;
        }
        if (!element.dataset.vellumPasswordFieldId) {
            const random = window.crypto && window.crypto.randomUUID
                ? window.crypto.randomUUID()
                : `${Date.now()}-${Math.random().toString(16).slice(2)}`;
            element.dataset.vellumPasswordFieldId = `vellum-password-${random}`;
        }
        return element.dataset.vellumPasswordFieldId;
    }

    function isVisible(element) {
        if (!element) {
            return false;
        }
        const rect = element.getBoundingClientRect();
        const style = window.getComputedStyle(element);
        return rect.width > 0
            && rect.height > 0
            && style.display !== "none"
            && style.visibility !== "hidden";
    }

    function isRelevantInput(element) {
        if (!(element instanceof HTMLInputElement)) {
            return false;
        }
        if (element.disabled || element.readOnly || element.type === "hidden") {
            return false;
        }
        return ["text", "email", "password", "tel", "url", "search"].includes(element.type);
    }

    function isUsernameField(element) {
        if (!isRelevantInput(element)) {
            return false;
        }
        if (element.type === "password") {
            return false;
        }

        const joined = [
            element.name,
            element.id,
            element.placeholder,
            element.autocomplete,
            element.getAttribute("aria-label")
        ]
            .filter(Boolean)
            .join(" ")
            .toLowerCase();

        return element.type === "email"
            || joined.includes("email")
            || joined.includes("user")
            || joined.includes("login")
            || joined.includes("identifier")
            || element.autocomplete === "username";
    }

    function fieldKindFor(element) {
        if (!(element instanceof HTMLInputElement)) {
            return null;
        }

        if (element.type === "password") {
            return "password";
        }

        if (element.type === "email" || element.autocomplete === "email") {
            return "email";
        }

        if (isUsernameField(element)) {
            return "username";
        }

        return null;
    }

    function isNewPasswordField(element) {
        const joined = [
            element.name,
            element.id,
            element.placeholder,
            element.autocomplete,
            element.getAttribute("aria-label")
        ]
            .filter(Boolean)
            .join(" ")
            .toLowerCase();

        return element.autocomplete === "new-password"
            || joined.includes("confirm")
            || joined.includes("repeat")
            || joined.includes("new password")
            || joined.includes("create password");
    }

    function relevantFieldsFor(element) {
        const scope = element.form || element.closest("form") || document;
        const inputs = Array.from(scope.querySelectorAll("input"))
            .filter(isRelevantInput)
            .filter(isVisible);
        const passwordFields = inputs.filter((input) => input.type === "password");

        if (!passwordFields.length) {
            return null;
        }

        const firstPasswordIndex = inputs.findIndex((input) => input.type === "password");
        const usernameField = inputs
            .slice(0, firstPasswordIndex === -1 ? inputs.length : firstPasswordIndex)
            .reverse()
            .find(isUsernameField)
            || inputs.find(isUsernameField);

        const createAccount = passwordFields.length > 1 || passwordFields.some(isNewPasswordField);

        return {
            action: createAccount ? "createAccount" : "login",
            usernameField: usernameField || null,
            passwordFields
        };
    }

    function rectPayload(element) {
        const rect = element.getBoundingClientRect();
        return {
            x: rect.x,
            y: rect.y,
            width: rect.width,
            height: rect.height
        };
    }

    function focusPayload(element) {
        const group = relevantFieldsFor(element);
        if (!group) {
            return null;
        }

        const fieldKind = fieldKindFor(element);
        if (!fieldKind) {
            return null;
        }

        return {
            fieldID: ensureFieldID(element),
            hostname: window.location.hostname,
            action: group.action,
            fieldKind,
            usernameFieldID: ensureFieldID(group.usernameField),
            passwordFieldIDs: group.passwordFields.map(ensureFieldID).filter(Boolean),
            rect: rectPayload(element)
        };
    }

    let rectUpdateRAF = null;
    let viewportListenersAttached = false;

    function attachViewportListeners() {
        if (viewportListenersAttached) return;
        viewportListenersAttached = true;
        window.addEventListener("scroll", scheduleRectUpdate, { capture: true, passive: true });
        window.addEventListener("resize", scheduleRectUpdate, { capture: true, passive: true });
    }

    function detachViewportListeners() {
        if (!viewportListenersAttached) return;
        viewportListenersAttached = false;
        window.removeEventListener("scroll", scheduleRectUpdate, true);
        window.removeEventListener("resize", scheduleRectUpdate, true);
        if (rectUpdateRAF !== null) {
            window.cancelAnimationFrame(rectUpdateRAF);
            rectUpdateRAF = null;
        }
    }

    function scheduleRectUpdate() {
        if (!activeField) {
            detachViewportListeners();
            return;
        }
        if (rectUpdateRAF !== null) {
            return;
        }
        rectUpdateRAF = window.requestAnimationFrame(() => {
            rectUpdateRAF = null;
            if (!activeField || !isVisible(activeField)) {
                return;
            }
            send({
                type: "rect",
                fieldID: ensureFieldID(activeField),
                rect: rectPayload(activeField)
            });
        });
    }

    function emitFocus(element) {
        const payload = focusPayload(element);
        if (!payload) {
            activeField = null;
            detachViewportListeners();
            return;
        }

        if (blurTimeout) {
            clearTimeout(blurTimeout);
            blurTimeout = null;
        }

        activeField = element;
        attachViewportListeners();
        send({
            type: "focus",
            focus: payload
        });
    }

    function handleFocus(event) {
        const target = event.target;
        if (!(target instanceof HTMLInputElement)) {
            return;
        }
        if (target.type !== "password") {
            const scope = target.form || document;
            if (!scope.querySelector('input[type="password"]')) {
                if (activeField) {
                    activeField = null;
                    detachViewportListeners();
                }
                return;
            }
        }
        emitFocus(target);
    }

    function handleBlur(event) {
        const target = event.target;
        if (!(target instanceof HTMLInputElement)) {
            return;
        }
        if (!activeField && target.type !== "password") {
            return;
        }

        blurTimeout = window.setTimeout(() => {
            if (document.activeElement !== target) {
                activeField = null;
                detachViewportListeners();
                send({
                    type: "blur",
                    fieldID: ensureFieldID(target)
                });
            }
        }, 50);
    }

    function handleSubmit(event) {
        const form = event.target;
        if (!(form instanceof HTMLFormElement)) {
            return;
        }

        const inputs = Array.from(form.querySelectorAll("input"))
            .filter(isRelevantInput)
            .filter(isVisible);
        const passwordFields = inputs.filter((input) => input.type === "password" && input.value);

        if (!passwordFields.length) {
            return;
        }

        const usernameField = inputs.find((input) => isUsernameField(input) && input.value);
        const createAccount = passwordFields.length > 1 || passwordFields.some(isNewPasswordField);
        const chosenPassword = passwordFields[passwordFields.length - 1].value;

        send({
            type: "submit",
            submit: {
                hostname: window.location.hostname,
                username: usernameField ? usernameField.value : "",
                password: chosenPassword,
                action: createAccount ? "createAccount" : "login"
            }
        });
    }

    function sendKeyCommand(command) {
        send({
            type: "keyCommand",
            keyCommand: command
        });
    }

    function handleKeyDown(event) {
        if (!overlayKeyboardNavigationState.active || !activeField || event.target !== activeField) {
            return;
        }

        switch (event.key) {
        case "ArrowDown":
            event.preventDefault();
            event.stopPropagation();
            sendKeyCommand("moveDown");
            break;
        case "ArrowUp":
            event.preventDefault();
            event.stopPropagation();
            sendKeyCommand("moveUp");
            break;
        case "Enter":
            event.preventDefault();
            event.stopPropagation();
            sendKeyCommand("activate");
            break;
        case "Escape":
            event.preventDefault();
            event.stopPropagation();
            sendKeyCommand("dismiss");
            break;
        default:
            break;
        }
    }

    function fillField(element, value, highlightColor) {
        if (!element || typeof value !== "string") {
            return;
        }

        const originalBackground = element.style.backgroundColor;
        element.focus();

        const prototype = element instanceof HTMLTextAreaElement
            ? HTMLTextAreaElement.prototype
            : HTMLInputElement.prototype;
        const descriptor = Object.getOwnPropertyDescriptor(prototype, "value");

        if (descriptor && typeof descriptor.set === "function") {
            descriptor.set.call(element, value);
        } else {
            element.value = value;
        }

        const isPassword = element.type === "password";
        element.dispatchEvent(new InputEvent("input", {
            bubbles: true,
            composed: true,
            data: isPassword ? null : value,
            inputType: "insertReplacementText"
        }));
        element.dispatchEvent(new Event("change", { bubbles: true, composed: true }));
        element.style.backgroundColor = highlightColor;
        window.setTimeout(() => {
            element.style.backgroundColor = originalBackground;
        }, 1200);
    }

    function fieldByID(fieldID) {
        if (!fieldID) {
            return null;
        }

        if (window.CSS && typeof window.CSS.escape === "function") {
            return document.querySelector(`[data-vellum-password-field-id="${window.CSS.escape(fieldID)}"]`);
        }

        return Array.from(document.querySelectorAll("[data-vellum-password-field-id]"))
            .find((element) => element.dataset.vellumPasswordFieldId === fieldID) || null;
    }

    function submitFilledForm(request) {
        const submitSource = fieldByID(request.usernameFieldID)
            || (request.passwordFieldIDs || []).map(fieldByID).find(Boolean);
        const form = submitSource && submitSource.form;

        if (!form) {
            return;
        }

        window.setTimeout(() => {
            if (typeof form.requestSubmit === "function") {
                form.requestSubmit();
                return;
            }

            const submitControl = form.querySelector("button[type=\"submit\"], input[type=\"submit\"]");
            if (submitControl && typeof submitControl.click === "function") {
                submitControl.click();
                return;
            }

            form.submit();
        }, 0);
    }

    let keyDownListenerAttached = false;

    function syncKeyDownListener(active) {
        if (active && !keyDownListenerAttached) {
            keyDownListenerAttached = true;
            document.addEventListener("keydown", handleKeyDown, true);
        } else if (!active && keyDownListenerAttached) {
            keyDownListenerAttached = false;
            document.removeEventListener("keydown", handleKeyDown, true);
        }
    }

    const vellumPasswordManagerAPI = {
        fillCredentials(payload) {
            const request = typeof payload === "string" ? JSON.parse(payload) : payload;
            const highlightColor = request.highlightColor || "#E8F5E9";

            if (request.usernameFieldID && typeof request.username === "string") {
                fillField(fieldByID(request.usernameFieldID), request.username, highlightColor);
            }

            (request.passwordFieldIDs || []).forEach((fieldID) => {
                fillField(fieldByID(fieldID), request.password, highlightColor);
            });

            if (request.submitAfterFill) {
                submitFilledForm(request);
            }
        },
        setOverlayKeyboardActive(payload) {
            const isActive = typeof payload === "string"
                ? JSON.parse(payload)
                : Boolean(payload);
            overlayKeyboardNavigationState.active = isActive;
            syncKeyDownListener(isActive);
        }
    };
    try {
        Object.defineProperty(window, "__vellumPasswordManager", {
            value: vellumPasswordManagerAPI,
            enumerable: false,
            configurable: true
        });
    } catch (_) {}

    document.addEventListener("focusin", handleFocus, true);
    document.addEventListener("focusout", handleBlur, true);
    document.addEventListener("submit", handleSubmit, true);
})();
