// barra-1463 ronda 2: el sprite de la cabecera sigue la actividad del chat
// (antes siempre HeaderMascotState.idle): trabaja con el turno vivo y espera
// cuando el turno pide algo al usuario.
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/widgets/floating_chat_header.dart';
import 'package:hermes_android/core/widgets/mascot/header_mascot.dart';

void main() {
  test('el estado de la cabecera sale de la actividad del chat', () {
    expect(
      headerMascotStateOf(turnActive: false, waitingForUser: false),
      HeaderMascotState.idle,
    );
    expect(
      headerMascotStateOf(turnActive: true, waitingForUser: false),
      HeaderMascotState.working,
    );
    expect(
      headerMascotStateOf(turnActive: true, waitingForUser: true),
      HeaderMascotState.waiting,
    );
  });
}
