// The projects center as the app opens it (drawer, dock, profile hub). One
// builder so the three places never drift apart.
//
// No Console Agents here (v57, approved 03-Dec): neither the «Agentes del
// servidor» row nor a folder's agent sessions. Agents work for threads; a
// folder shows its chats. «Agentes del servidor» is still reached from
// Conversations, the chat's «talk to» and the app's own route.
import '../../screens/projects_center_screen.dart';
import '../../services/connection_manager.dart';
import '../../services/desktop_control_gateway.dart';

ProjectsCenterScreen projectsCenterWithAgents({
  required SavedConnection connection,
  required ConnectionManager connectionManager,
  required HermesDesktopControlGateway gateway,
}) => ProjectsCenterScreen(
  connection: connection,
  connectionManager: connectionManager,
  gateway: gateway,
);
