import QtQuick
import org.kde.plasma.plasma5support as P5Support

Item {
    id: root

    signal exited(string cmd, int exitCode, int exitStatus, string stdout, string stderr)

    function run(cmd) {
        if (cmd && cmd !== "") {
            execSource.connectSource(cmd);
        }
    }

    function stop(cmd) {
        if (cmd && cmd !== "") {
            execSource.disconnectSource(cmd);
        }
    }

    P5Support.DataSource {
        id: execSource
        engine: "executable"
        connectedSources: []
        onNewData: function (source, data) {
            root.exited(
                source,
                data["exit code"] ?? 0,
                data["exit status"] ?? 0,
                data["stdout"] ?? "",
                data["stderr"] ?? ""
            );
            disconnectSource(source);
        }
    }
}
