
`default_nettype none

module tt_um_weight_cache (
    input  wire [7:0] ui_in,
    output wire [7:0] uo_out,
    input  wire [7:0] uio_in,
    output wire [7:0] uio_out,
    output wire [7:0] uio_oe,
    input  wire       ena,
    input  wire       clk,
    input  wire       rst_n
);

    // Initial architecture: 4 lines x 32 data bits.
    // Precision: 00=INT2, 01=INT4, 10=INT8.

    localparam [2:0]
        OP_NOP    = 3'b000,
        OP_CONFIG = 3'b001,
        OP_LOAD   = 3'b010,
        OP_EXEC   = 3'b011,
        OP_READ   = 3'b100,
        OP_CLEAR  = 3'b101,
        OP_DIAG   = 3'b110;

    localparam [2:0]
        S_IDLE = 3'd0,
        S_REFILL = 3'd1,
        S_TURN = 3'd2,
        S_OUTPUT = 3'd3,
        S_EXEC = 3'd4;

    wire [2:0] opcode = ui_in[7:5];
    wire [1:0] mode = ui_in[4:3];
    wire valid_cmd = ui_in[2];
    wire last_cmd = ui_in[1];
    wire start_cmd = ui_in[0];

    reg [31:0] data_mem [0:3];
    reg [5:0] tag_mem [0:3];
    reg [1:0] fmt_mem [0:3];
    reg [3:0] valid_mem;

    reg [8:0] address_reg;
    reg [4:0] weight_index;

    reg [2:0] state;
    reg [1:0] refill_count;
    reg [31:0] refill_buffer;
    reg [8:0] refill_address;
    reg [1:0] refill_mode;
    reg refill_active;

    reg [7:0] result_reg;
    reg hit_reg;
    reg miss_reg;
    reg data_valid_reg;
    reg error_reg;
    reg done_reg;

    reg [7:0] output_reg;
    reg [7:0] selected_weight;
    reg [31:0] shifted_line;

    reg [1:0] lookup_index;
    reg [5:0] lookup_tag;
    reg [1:0] lookup_mode;
    reg [5:0] selected_tag;
    reg selected_valid;
    reg [31:0] cache_read_data;
    reg [1:0] cache_read_fmt;


    wire [1:0] address_index = address_reg[1:0];
    wire [5:0] address_tag = address_reg[7:2];

    wire ready = (state == S_IDLE);
    wire busy = (state == S_REFILL || state == S_TURN);
    wire output_active = (state == S_OUTPUT);

    assign uio_out = output_reg;
    assign uio_oe = output_active ? 8'hFF : 8'h00;

    assign uo_out = {
        1'b0,
        data_valid_reg,
        miss_reg,
        hit_reg,
        error_reg,
        done_reg,
        busy,
        ready
    };

    reg [1:0] byte_index;
    reg [31:0] selected_line;
    reg [1:0] exec_mode;
    reg [7:0] selected_byte;
    reg [3:0] selected_nibble;
    reg [1:0] selected_pair;

    always @(*) begin
        lookup_index = address_index;
        lookup_tag = address_tag;
        // Explicit bank selection isolates address-index decode from
        // tag comparison and cache data read muxing.
        case (address_index)
            2'd0: begin
                selected_tag = tag_mem[0];
                selected_valid = valid_mem[0];
                cache_read_data = data_mem[0];
                cache_read_fmt = fmt_mem[0];
            end
            2'd1: begin
                selected_tag = tag_mem[1];
                selected_valid = valid_mem[1];
                cache_read_data = data_mem[1];
                cache_read_fmt = fmt_mem[1];
            end
            2'd2: begin
                selected_tag = tag_mem[2];
                selected_valid = valid_mem[2];
                cache_read_data = data_mem[2];
                cache_read_fmt = fmt_mem[2];
            end
            default: begin
                selected_tag = tag_mem[3];
                selected_valid = valid_mem[3];
                cache_read_data = data_mem[3];
                cache_read_fmt = fmt_mem[3];
            end
        endcase
        lookup_mode = cache_read_fmt;

        case (exec_mode)
            2'b00: byte_index = weight_index[3:2];
            2'b01: byte_index = weight_index[2:1];
            2'b10: byte_index = weight_index[1:0];
            default: byte_index = 2'd0;
        endcase

        case (byte_index)
            2'd0: selected_byte = selected_line[7:0];
            2'd1: selected_byte = selected_line[15:8];
            2'd2: selected_byte = selected_line[23:16];
            default: selected_byte = selected_line[31:24];
        endcase

        selected_nibble = weight_index[0] ?
            selected_byte[7:4] : selected_byte[3:0];

        case (weight_index[1:0])
            2'd0: selected_pair = selected_byte[1:0];
            2'd1: selected_pair = selected_byte[3:2];
            2'd2: selected_pair = selected_byte[5:4];
            default: selected_pair = selected_byte[7:6];
        endcase

        case (exec_mode)
            2'b00: selected_weight =
                {{6{selected_pair[1]}}, selected_pair};
            2'b01: selected_weight =
                {{4{selected_nibble[3]}}, selected_nibble};
            2'b10: selected_weight = selected_byte;
            default: selected_weight = 8'd0;
        endcase
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            valid_mem <= 4'b0;
            address_reg <= 9'd0;
            weight_index <= 5'd0;
            state <= S_IDLE;
            refill_count <= 2'd0;
            refill_buffer <= 32'd0;
            refill_address <= 9'd0;
            refill_mode <= 2'b00;
            refill_active <= 1'b0;
            result_reg <= 8'd0;
            selected_line <= 32'd0;
            exec_mode <= 2'd0;
            output_reg <= 8'd0;
            hit_reg <= 1'b0;
            miss_reg <= 1'b0;
            data_valid_reg <= 1'b0;
            error_reg <= 1'b0;
            done_reg <= 1'b0;

        end else if (ena) begin
            done_reg <= 1'b0;

            case (state)
                S_IDLE: begin
                    if (valid_cmd) begin
                        case (opcode)
                            OP_NOP: begin
                                // No operation.
                            end

                            OP_CONFIG: begin
                                if (start_cmd && !last_cmd) begin
                                    address_reg[7:0] <= uio_in;
                                end else if (last_cmd && !start_cmd) begin
                                    if (uio_in[7:1] == 0)
                                        address_reg[8] <= uio_in[0];
                                    else
                                        error_reg <= 1'b1;
                                end else if (!start_cmd && !last_cmd) begin
                                    if (uio_in[7:5] == 0)
                                        weight_index <= uio_in[4:0];
                                    else
                                        error_reg <= 1'b1;
                                end else begin
                                    error_reg <= 1'b1;
                                end
                            end

                            OP_LOAD: begin
                                if (start_cmd && !last_cmd &&
                                    mode != 2'b11) begin
                                    refill_address <= address_reg;
                                    refill_mode <= mode;
                                    refill_buffer <= {uio_in, 24'd0};
                                    refill_count <= 2'd1;
                                    state <= S_REFILL;
                                    refill_active <= 1'b1;
                                    data_valid_reg <= 1'b0;
                                end else begin
                                    error_reg <= 1'b1;
                                end
                            end

                            OP_EXEC: begin
                                if (start_cmd || last_cmd) begin
                                    error_reg <= 1'b1;
                                end else if (selected_valid &&
                                    selected_tag == address_tag) begin

                                    if ((lookup_mode == 2'b00 && weight_index < 16) ||
                                        (lookup_mode == 2'b01 &&
                                         weight_index < 8) ||
                                        (lookup_mode == 2'b10 &&
                                         weight_index < 4)) begin
                                        selected_line <= cache_read_data;
                                        exec_mode <= cache_read_fmt;
                                        state <= S_EXEC;
                                    end else begin
                                        error_reg <= 1'b1;
                                        data_valid_reg <= 1'b0;
                                    end
                                end else begin
                                    result_reg <= 8'd0;
                                    hit_reg <= 1'b0;
                                    miss_reg <= 1'b1;
                                    data_valid_reg <= 1'b0;
                                    done_reg <= 1'b1;
                                end
                            end

                            OP_READ: begin
                                if (!start_cmd && !last_cmd) begin
                                    output_reg <= result_reg;
                                    state <= S_TURN;
                                end else begin
                                    error_reg <= 1'b1;
                                end
                            end

                            OP_CLEAR: begin
                                if (start_cmd && !last_cmd) begin
                                    valid_mem <= 4'b0;
                                    hit_reg <= 1'b0;
                                    miss_reg <= 1'b0;
                                    data_valid_reg <= 1'b0;
                                    done_reg <= 1'b1;
                                end else if (!start_cmd && !last_cmd) begin
                                    error_reg <= 1'b0;
                                    done_reg <= 1'b1;
                                end else begin
                                    error_reg <= 1'b1;
                                end
                            end

                            OP_DIAG: begin
                                if (!start_cmd && !last_cmd) begin
                                    output_reg <= {
                                        4'd0,
                                        error_reg,
                                        miss_reg,
                                        hit_reg,
                                        data_valid_reg
                                    };
                                    state <= S_TURN;
                                end else begin
                                    error_reg <= 1'b1;
                                end
                            end

                            default: error_reg <= 1'b1;
                        endcase
                    end
                end

                S_EXEC: begin
                    result_reg <= selected_weight;
                    hit_reg <= 1'b1;
                    miss_reg <= 1'b0;
                    data_valid_reg <= 1'b1;
                    done_reg <= 1'b1;
                    state <= S_IDLE;
                end

                S_REFILL: begin
                    if (valid_cmd && opcode == OP_LOAD &&
                        mode == refill_mode) begin

                        if (refill_count == 2'd3 && last_cmd &&
                            !start_cmd) begin

                            valid_mem[refill_address[1:0]] <= 1'b1;

                            state <= S_IDLE;
                            refill_active <= 1'b0;
                            done_reg <= 1'b1;
                            refill_count <= 2'd0;

                        end else if (refill_count < 2'd3 &&
                                     !start_cmd && !last_cmd) begin
                            refill_buffer <=
                                {uio_in, refill_buffer[31:8]};
                            refill_count <= refill_count + 1'b1;
                        end else begin
                            error_reg <= 1'b1;
                            state <= S_IDLE;
                            refill_active <= 1'b0;
                        end
                    end else begin
                        error_reg <= 1'b1;
                        state <= S_IDLE;
                        refill_active <= 1'b0;
                    end
                end

                S_TURN: begin
                    state <= S_OUTPUT;
                end

                S_OUTPUT: begin
                    state <= S_IDLE;
                end

                default: begin
                    state <= S_IDLE;
                    error_reg <= 1'b1;
                end
            endcase
        end
    end

    // Cache payload/tag/format bits need no reset: valid_mem is reset and
    // invalid lines are never read by the externally observable execution path.
    // Isolate the memory write path from the asynchronously reset control FSM.
    wire refill_commit = ena && refill_active && valid_cmd &&
                         (opcode == OP_LOAD) && (mode == refill_mode) &&
                         (refill_count == 2'd3) && last_cmd && !start_cmd;

    always @(posedge clk) begin
        if (rst_n && refill_commit) begin
            data_mem[refill_address[1:0]] <= {uio_in, refill_buffer[31:8]};
            tag_mem[refill_address[1:0]] <= refill_address[7:2];
            fmt_mem[refill_address[1:0]] <= refill_mode;
        end
    end

    wire _unused = &{1'b0};

endmodule

`default_nettype wire
