module modules.toolchain_advisor.settings_dialog;

import dui;
import ui.kit;
import ui.modal;
import modules.toolchain_advisor.settings;

private final class AdvisorSettingsModal : Modal
{
    string dataRoot;
    void delegate(string) onSave;
    State!string url;
    bool iconPreview;

    this(string dataRoot, string currentRepoUrl, void delegate(string) onSave)
    {
        super("Stack Advisor settings");
        this.dataRoot = dataRoot;
        this.onSave = onSave;
        url = currentRepoUrl;
        iconPreview = loadAdvisorSettings(dataRoot).previewVariant == "icon";
    }

    override Widget build() @trusted
    {
        return Col(
            Muted("Git repository URL for toolchain advisor definitions (SDL). DevCentr syncs via git clone/pull only—not HTTP download."),
            formRow("Definitions repo URL", Field(&url, "https://github.com/dev-centr/stack-advisor.git", () @trusted { save(); })),
            Label("Preview beside each list", LabelStyle.headline),
            Muted("Example screenshot shows an example app and keeps list icons solid. Large icon shows the selected item's icon and draws list icons 60% transparent."),
            Row(StyledButton("Example screenshot", iconPreview ? ButtonVariant.bordered : ButtonVariant.accent,
                    () @trusted { iconPreview = false; }),
                StyledButton("Large icon", iconPreview ? ButtonVariant.accent : ButtonVariant.bordered,
                    () @trusted { iconPreview = true; })),
            Row(PrimaryBtn("Save", () @trusted { save(); }), Btn("Cancel", () @trusted { closeModal(this); })));
    }

    private void save()
    {
        auto s = loadAdvisorSettings(dataRoot);
        s.definitionsRepoUrl = url.value;
        s.previewVariant = iconPreview ? "icon" : "screenshot";
        saveAdvisorSettings(dataRoot, s);
        closeModal(this);
        if (onSave !is null)
            onSave(s.definitionsRepoUrl);
    }
}

void showAdvisorSettingsDialog(string dataRoot, string currentRepoUrl, void delegate(string newRepoUrl) onSave)
{
    pushModal(new AdvisorSettingsModal(dataRoot, currentRepoUrl, onSave));
}
