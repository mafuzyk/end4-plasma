pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io
import qs
import qs.modules.common
import qs.modules.common.functions

Singleton {
    id: root

    property var consumers: []

    function setDemand(consumer, active) {
        const present = consumers.includes(consumer);
        if (active === present) return;
        consumers = active ? consumers.concat(consumer) : consumers.filter(item => item !== consumer);
    }

    Process {
        running: GlobalStates.cavaAvailable && root.consumers.length > 0
        command: ["cava", "-p", `${FileUtils.trimFileProtocol(Directories.scriptPath)}/cava/raw_output_config.txt`]
        onRunningChanged: if (!running) GlobalStates.visualizerPoints = []
        stdout: SplitParser {
            onRead: data => GlobalStates.visualizerPoints = data.split(";").map(p => parseFloat(p.trim())).filter(p => !isNaN(p))
        }
    }
}
