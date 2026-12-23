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

    this(string dataRoot, string currentRepoUrl, void delegate(string) onSave)
    {
        super("Stack Advisor settings");
        this.dataRoot = dataRoot;
        this.onSave = onSave;
        url = currentRepoUrl;
    }

    override Widget build() @trusted
    {
        return Col(
            Muted("Git repository URL for toolchain advisor definitions (SDL). DevCentr syncs via git clone/pull only—not HTTP download."),
            formRow("Definitions repo URL", Field(&url, "https://github.com/dev-centr/stack-advisor.git", () @trusted { save(); })),
            Row(PrimaryBtn("Save", () @trusted { save(); }), Btn("Cancel", () @trusted { closeModal(this); })));
    }

    private void save()
    {
        auto s = loadAdvisorSettings(dataRoot);
        s.definitionsRepoUrl = url.value;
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
