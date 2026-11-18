import 'package:flutter/material.dart';

/// Routes.ownerTrip(rideId): the car owner's trip screen. Stub; fe-owner fills it.
class OwnerTripScreen extends StatelessWidget {
  const OwnerTripScreen({super.key, required this.rideId});
  final String rideId;

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Your trip')),
        body: const Center(child: Text('Trip controls coming soon')),
      );
}
