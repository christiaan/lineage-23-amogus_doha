# Fixture worklist

| Method | Called when | Status | Consequence | Owner |
|---|---|---|---|---|
| `IRadioVoice.get/setTtyMode`, `getPreferredVoicePrivacy` | TTY change | N/S | x | none |
| `IRadioNetwork.setLinkCapacityReportingCriteria` | boot | N/S | x | none |
| `IRadioNetwork.getBarringInfo` | boot | N/S | x | none |
| `IRadioNetwork.getCellInfoList` | boot | stub OK, empty list | x | #360 |
| `IRadioModem.getModemStackStatus` | boot | real | x | #360 |
| `IRadioSim.getIccCardStatus` | boot | real | x | #360 |
| `IRadioNetwork.getSignalStrength` | boot | stub OK | x | #360 |
| `IRadioNetwork.setCellularIdentifierTransparencyEnabled` (RILJ: `SET_CELLULAR_IDENTIFIER_DISCLOSED_ENABLED`), `isCellularIdentifierTransparencyEnabled` | boot | N/S | x | none |
| `IRadioNetwork.set/isSecurityAlgorithmsUpdatedEnabled` | boot | N/S | x | none |
| `IRadioSim.iccCloseLogicalChannel`, `IRadioVoice.cancelPendingUssd`, `IRadioNetwork.setNetworkSelectionModeAutomatic` | USSD, SIM | N/S | x | none |
| `IRadioConfig.getSimTypeInfo` | boot | N/S | x | #281 |

| Method | With NOT_SUPPORTED | With empty | Choice |
|---|---|---|---|
| `getDeviceIdentity` | a | b | **Implemented** here |
| `setNullCipherAndIntegrityEnabled` | a | b | **Stays NOT_SUPPORTED** |
