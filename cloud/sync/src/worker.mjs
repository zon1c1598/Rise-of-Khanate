import {createWorker} from "./worker-core.mjs";
import {startPhone} from "./test-phone.mjs";

export default createWorker({profile:"synthetic",testPhone:startPhone});
