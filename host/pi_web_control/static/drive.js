/* Curvature steering at driving speed, smoothly blended to a pivot near rest. */
function joystickAxis(value, deadzone = 0.08) {
  const magnitude = Math.min(1, Math.abs(value));
  return magnitude <= deadzone ? 0 : Math.sign(value) * (magnitude - deadzone) / (1 - deadzone);
}

function normalizeTank(throttle, turn) {
  const speed = Math.min(1, Math.abs(throttle));
  const steering = Math.max(-1, Math.min(1, turn));
  const pivot = Math.max(0, 1 - speed / 0.25);
  const curve = speed * steering;
  let left = (throttle + curve) / (1 + Math.abs(steering));
  let right = (throttle - curve) / (1 + Math.abs(steering));
  left = left * (1 - pivot) + (throttle + steering) * pivot;
  right = right * (1 - pivot) + (throttle - steering) * pivot;
  const scale = Math.max(1, Math.abs(left), Math.abs(right));
  return {left:left / scale, right:right / scale, throttle, turn};
}

if (typeof module !== 'undefined') module.exports = {joystickAxis, normalizeTank};
